//
//  SettingsWindow.swift
//  rootshell
//
//  The Mac Settings window: a single scene of its own, with the sections in
//  a sidebar, so terminal windows stay usable while it is open.
//

#if targetEnvironment(macCatalyst)

import SwiftUI
import UIKit
import os

/// Opens the Settings window, or brings the open one forward, and tells the
/// scene delegate which scene it is.
@MainActor
@Observable
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    nonisolated static let sceneID = "settings"
    /// Matched by the scene's `handlesExternalEvents`. Must not contain any
    /// pattern the terminal scene matches ("ssh", "rootshell", ...).
    nonisolated static let eventIdentifier = "settings-window"

    private nonisolated static let activityType = "com.rootshell.settings"
    /// Scene points, which the Mac draws smaller than its own.
    nonisolated static let sidebarWidth: CGFloat = 230
    /// One width, like System Settings: every screen was laid out for a
    /// phone or a 420-point side panel and looks wrong stretched, so the
    /// window grows in height only.
    private nonisolated static let width = sidebarWidth + 520
    private nonisolated static let minimumHeight: CGFloat = 520
    /// Mac screen points, like every `systemFrame` here.
    private nonisolated static let defaultSize = CGSize(width: 578, height: 640)
    private nonisolated static let sessionIDKey = "settingsWindow.sceneSessionID"
    private nonisolated static let frameKey = "settingsWindow.frame"
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "SettingsWindow")

    /// A screen requested through `show(_:)`, consumed by the window's view.
    var pendingDestination: SettingsDestination?

    /// Persisted so a scene the system restores at launch is still recognized.
    @ObservationIgnored
    private var sessionID = UserDefaults.standard.string(forKey: SettingsWindowController.sessionIDKey)
    @ObservationIgnored
    private var isOpening = false
    /// Where a connecting window belongs, held until its scene is on screen.
    /// A new scene reports frames of its own first, which must not be saved
    /// over the user's.
    @ObservationIgnored
    private var pendingFrame: CGRect?
    /// Catches the new NSWindow as it is ordered in.
    @ObservationIgnored
    private var newWindowWaiter: WindowNotificationWaiter?
    /// Transparent from the moment it is ordered in until its frame has
    /// settled, so the window never shows content laid out for another size.
    @ObservationIgnored
    private weak var hiddenWindow: NSObject?
    /// The frame's last step has landed and been laid out.
    @ObservationIgnored
    private var isSettled = false
    /// The scene has reported the first step's frame, so the next other
    /// frame is the last step's and not the one it started at.
    @ObservationIgnored
    private var sawFirstStep = false
    @ObservationIgnored
    private var geometryObservation: NSKeyValueObservation?
    /// Bumped per open, so a late callback from an earlier one does nothing.
    @ObservationIgnored
    private var opening = 0

    private init() {}

    private var session: UISceneSession? {
        guard let sessionID else { return nil }
        return UIApplication.shared.openSessions.first { $0.persistentIdentifier == sessionID }
    }

    // MARK: - Opening and closing

    func show(_ destination: SettingsDestination? = nil) {
        if let destination { pendingDestination = destination }
        let session = session
        if let scene = session?.scene as? UIWindowScene {
            claimWindowIfNeeded()
            CatalystSceneDelegate.bringToFront(scene)
            return
        }
        guard !isOpening else { return }
        isOpening = true
        finishOpening()
        opening &+= 1
        isSettled = false
        watchForNewWindow()
        let activity = NSUserActivity(activityType: Self.activityType)
        activity.targetContentIdentifier = Self.eventIdentifier
        UIApplication.shared.requestSceneSessionActivation(session, userActivity: activity, options: nil) { error in
            Self.logger.error("Failed to open the Settings window: \(error.localizedDescription)")
            Task { @MainActor in
                SettingsWindowController.shared.isOpening = false
                SettingsWindowController.shared.finishOpening()
            }
        }
    }

    /// The menu's Close command while Settings is the key window. Returns
    /// false when another window is key, leaving Close to the terminal.
    func closeIfKey() -> Bool {
        guard isKey, let session else { return false }
        if let scene = session.scene as? UIWindowScene { saveFrame(of: scene) }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
        return true
    }

    // MARK: - Scene identity

    func owns(_ scene: UIScene) -> Bool {
        sessionID != nil && scene.session.persistentIdentifier == sessionID
    }

    func ownsWindow(_ nsWindow: NSObject) -> Bool {
        claimWindowIfNeeded()
        return sessionID != nil && WindowAccessor.sceneSessionId(for: nsWindow) == sessionID
    }

    var isKey: Bool {
        guard let sessionID, let scene = session?.scene as? UIWindowScene else { return false }
        claimWindowIfNeeded()
        return WindowAccessor.keyState(forSceneSessionId: sessionID)
            ?? (scene.keyWindow?.traitCollection.activeAppearance == .active)
    }

    // MARK: - Scene delegate hooks

    /// Called for every connecting scene. Returns true, having sized and
    /// configured it, when the scene is the Settings window.
    func adopt(_ scene: UIWindowScene, options: UIScene.ConnectionOptions) -> Bool {
        let requested = options.userActivities.contains { $0.activityType == Self.activityType }
        guard requested || owns(scene) else { return false }
        isOpening = false
        sessionID = scene.session.persistentIdentifier
        UserDefaults.standard.set(sessionID, forKey: Self.sessionIDKey)

        scene.title = String(localized: "Settings")
        scene.sizeRestrictions?.minimumSize = CGSize(width: Self.width, height: Self.minimumHeight)
        scene.sizeRestrictions?.maximumSize = CGSize(width: Self.width, height: .greatestFiniteMagnitude)
        // Zoom, like other Settings windows, instead of a full-screen space.
        scene.sizeRestrictions?.allowsFullScreen = false
        // No title bar strip: the sidebar runs the window's full height.
        scene.titlebar?.titleVisibility = .hidden
        scene.titlebar?.toolbar = nil
        let frame = savedFrame(for: scene) ?? defaultFrame(for: scene)
        pendingFrame = frame
        // Born at its frame, before it is first shown.
        CatalystSceneDelegate.requestGeometry(frame, for: scene)
        return true
    }

    // MARK: - Hidden until settled

    /// Catalyst creates the NSWindow only after the scene is active and
    /// orders it in at once, so it is caught inside that order-in.
    private func watchForNewWindow() {
        newWindowWaiter?.cancel()
        let before = Set(WindowAccessor.applicationWindows().map { ObjectIdentifier($0) })
        newWindowWaiter = WindowNotificationWaiter(
            names: WindowNotificationWaiter.orderedIn,
            // Past this the scene has stopped short: the backstop takes over.
            fallback: 2,
            matches: { [weak self] window in
                self?.isNewSettingsWindow(window, before: before) ?? false
            }
        ) { [weak self] window in
            guard let self else { return }
            newWindowWaiter = nil
            if let window { hide(window) }
        }
    }

    private func stopWatchingForNewWindow() {
        newWindowWaiter?.cancel()
        newWindowWaiter = nil
    }

    /// New since `show`, untagged or already Settings', and at the Settings
    /// scene's frame.
    private func isNewSettingsWindow(_ window: NSObject, before: Set<ObjectIdentifier>) -> Bool {
        guard hiddenWindow == nil, let sessionID,
              !before.contains(ObjectIdentifier(window)),
              WindowAccessor.sceneSessionId(for: window).map({ $0 == sessionID }) ?? true,
              let scene = session?.scene as? UIWindowScene
        else { return false }
        return WindowAccessor.frameMatches(window, systemFrame: scene.effectiveGeometry.systemFrame)
    }

    /// Makes the window transparent and tags it as Settings'.
    private func hide(_ window: NSObject) {
        guard let sessionID else { return }
        WindowAccessor.setSceneSessionClaim(sessionID, for: window)
        window.setValue(NSNumber(value: 0.0), forKey: "alphaValue")
        hiddenWindow = window
        if isSettled {
            // Laid out at its frame already: show it once this turn has drawn.
            later { self.revealWindow() }
        }
        scheduleOpeningBackstop()
    }

    /// Watches the forced layout from before its first step: settled at the
    /// first frame other than the first step's once that has been seen. A
    /// first step the system never reports leaves it to the backstop.
    private func watchSettling(_ scene: UIWindowScene, at frame: CGRect) {
        sawFirstStep = false
        geometryObservation = scene.observe(\.effectiveGeometry, options: [.new]) { [weak self] scene, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Self.isPrimed(scene.effectiveGeometry.systemFrame.size, target: frame) {
                    self.sawFirstStep = true
                } else if self.sawFirstStep {
                    self.didSettle(scene)
                }
            }
        }
    }

    /// At the first step: one point off in height. After it, any other size
    /// is final, including one the system constrained the request to.
    private static func isPrimed(_ size: CGSize, target: CGRect) -> Bool {
        abs(size.width - target.width) < 0.5 && abs(abs(size.height - target.height) - 1) < 0.5
    }

    private func didSettle(_ scene: UIWindowScene) {
        geometryObservation?.invalidate()
        geometryObservation = nil
        isSettled = true
        for window in scene.windows where window.windowLevel == .normal {
            window.layoutIfNeeded()
        }
        // Next turn, after this one's commit carries the settled layout.
        later { self.revealWindow() }
    }

    /// Never left invisible or watching, whatever the scene does next. A
    /// rejected last step lands here too.
    private func scheduleOpeningBackstop() {
        later(after: 1) {
            self.finishOpening()
        }
    }

    /// Stops watching and shows whatever is still hidden: at the backstop,
    /// on a failed open, and before the next open starts.
    private func finishOpening() {
        stopWatchingForNewWindow()
        geometryObservation?.invalidate()
        geometryObservation = nil
        revealWindow()
    }

    /// Runs `body` later, unless another open has started meanwhile.
    private func later(after delay: TimeInterval = 0, _ body: @escaping () -> Void) {
        let opening = opening
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard self?.opening == opening else { return }
            body()
        }
    }

    /// Fades the window in, standing in for the order-front fade it missed
    /// while transparent.
    private func revealWindow() {
        guard let window = hiddenWindow else { return }
        hiddenWindow = nil
        guard let contextClass = NSClassFromString("NSAnimationContext") as? NSObject.Type,
              let animator = window.perform(NSSelectorFromString("animator"))?.takeUnretainedValue()
        else {
            window.setValue(NSNumber(value: 1.0), forKey: "alphaValue")
            return
        }
        _ = contextClass.perform(NSSelectorFromString("beginGrouping"))
        (contextClass.value(forKey: "currentContext") as? NSObject)?.setValue(0.15, forKey: "duration")
        // The animator can be a proxy rather than an NSObject: send it the
        // message without casting.
        animator.setValue(NSNumber(value: 1.0), forKey: "alphaValue")
        _ = contextClass.perform(NSSelectorFromString("endGrouping"))
    }

    /// Catalyst can expose the window backing before the navigation stack
    /// draws. Give it the detail pane's fill and lay out at the requested size.
    func prepareForDisplay(_ scene: UIWindowScene) {
        guard pendingFrame != nil else { return }
        for window in scene.windows where window.windowLevel == .normal {
            // A restored scene can precede LaunchGate. Don't read settings yet.
            if LaunchReadiness.shared.isReady {
                window.overrideUserInterfaceStyle = AppearanceManager.shared.currentAppearanceMode.interfaceStyle
                let theme = Self.theme(enabled: SettingsStore.shared.get(Settings.Theme.themedUI))
                window.backgroundColor = UIColor(theme.settingsBackground)
            } else {
                window.backgroundColor = .systemBackground
            }
            window.layoutIfNeeded()
        }
    }

    /// The global theme: this window follows no tab or window override.
    static func theme(enabled: Bool) -> ResolvedSheetTheme {
        guard enabled else { return .none }
        let manager = ThemeManager.shared
        return .resolve(themeColors: manager.currentThemeInfo?.colors, themeName: manager.currentTheme)
    }

    /// On screen for the first time: the frame again, now forcing the layout
    /// pass a window placed while connecting does not get.
    func sceneDidBecomeActive(_ scene: UIWindowScene) {
        guard let pendingFrame else { return }
        self.pendingFrame = nil
        scheduleOpeningBackstop()
        watchSettling(scene, at: pendingFrame)
        // The minimum in Mac points, from the fixed width's two measures. A
        // point of margin for rounding: at the minimum the first step goes up,
        // as a step below it is rejected and never reported.
        let minimumHeight = Self.minimumHeight * pendingFrame.width / Self.width + 1
        CatalystSceneDelegate.requestGeometry(
            pendingFrame, for: scene, forcingLayout: true, minimumHeight: minimumHeight)
    }

    /// Remembers where the user left the window.
    func saveFrame(of scene: UIWindowScene) {
        let frame = scene.effectiveGeometry.systemFrame
        guard pendingFrame == nil, frame.width >= 1, frame.height >= 1 else { return }
        UserDefaults.standard.set(NSCoder.string(for: frame), forKey: Self.frameKey)
    }

    private func savedFrame(for scene: UIWindowScene) -> CGRect? {
        guard let stored = UserDefaults.standard.string(forKey: Self.frameKey) else { return nil }
        let saved = NSCoder.cgRect(for: stored)
        // A spot on a display that has gone is not restored.
        guard saved.width >= 1, saved.height >= 1,
              CatalystSceneDelegate.clampToVisibleScreen(origin: saved.origin, size: saved.size, scene: scene) != nil
        else { return nil }
        return saved
    }

    /// A first open: centered, a little above the middle. The scene declares
    /// no default size, which the Mac applies in two visible steps.
    private func defaultFrame(for scene: UIWindowScene) -> CGRect {
        let screen = scene.screen.bounds
        let size = CGSize(
            width: min(Self.defaultSize.width, screen.width - 40),
            height: min(Self.defaultSize.height, screen.height - 80)
        )
        let origin = CGPoint(x: screen.midX - size.width / 2, y: max(40, (screen.height - size.height) / 3))
        return CGRect(origin: origin, size: size)
    }

    /// Tags the Settings NSWindow with its scene session. Terminal windows'
    /// accessors claim the key NSWindow when it is untagged, and would style
    /// this one as theirs; the tag also backs the key-state lookup above.
    /// Asked for lazily: the window has no settled frame to match while its
    /// scene is still connecting. Returns at once when tagged or not open.
    func claimWindowIfNeeded() {
        guard let sessionID,
              WindowAccessor.nsWindow(forSceneSessionId: sessionID) == nil,
              let scene = session?.scene as? UIWindowScene else { return }
        let frame = scene.effectiveGeometry.systemFrame
        // Visible only: a closed Settings window can linger at the same frame.
        let matches = WindowAccessor.applicationWindows().filter {
            ($0.value(forKey: "isVisible") as? Bool) == true
                && WindowAccessor.frameMatches($0, systemFrame: frame)
        }
        guard matches.count == 1, let window = matches.first else { return }
        WindowAccessor.setSceneSessionClaim(sessionID, for: window)
    }

    // MARK: - Actions that land in a terminal window

    /// Settings has no terminal behind it here, so the capture panel opens in
    /// the terminal window that was last in front.
    var openHTTPCapture: OpenHTTPCaptureAction? {
        #if !CHINA_BUILD && STANDALONE
        OpenHTTPCaptureAction { UIApplication.shared.menuOpenHTTPCapture(nil) }
        #else
        nil
        #endif
    }
}

// MARK: - Window content

private extension ResolvedSheetTheme {
    var settingsBackground: Color {
        themeColors?.background ?? Color(uiColor: .systemGroupedBackground)
    }
}

struct SettingsWindowView: View {
    private let controller = SettingsWindowController.shared
    @Setting(Settings.Theme.themedUI) private var themedUIEnabled

    @State private var section = SettingsSection.appearance
    @State private var path = NavigationPath()
    @State private var searchText = ""
    @State private var showDebugSettings = false
    @State private var isWindowActive = true

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let theme = SettingsWindowController.theme(enabled: themedUIEnabled)
        // Two fixed panes rather than a split view, which collapses its
        // sidebar at this width.
        HStack(spacing: 0) {
            sidebar
                .frame(width: SettingsWindowController.sidebarWidth)
            NavigationStack(path: $path) {
                SettingsSectionDetail(section: section, showDebugSettings: $showDebugSettings)
                    .settingsNavigationDestinations(showDebugSettings: $showDebugSettings)
            }
        }
        .background { SettingsToggleShortcut { _ = controller.closeIfKey() } }
        .background(theme.settingsBackground.ignoresSafeArea())
        .themedSheet(themeColors: theme.themeColors, accentColor: theme.accentColor, colorScheme: theme.colorScheme)
        .environment(\.openHTTPCapture, controller.openHTTPCapture)
        // A second request for Settings lands here, and nothing else does:
        // URLs and other activities belong to terminal windows.
        .handlesExternalEvents(
            preferring: [SettingsWindowController.eventIdentifier],
            allowing: [SettingsWindowController.eventIdentifier]
        )
        .onChange(of: controller.pendingDestination, initial: true) { _, destination in
            guard let destination else { return }
            controller.pendingDestination = nil
            show(destination.route)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            // Keep the first responder alive when the first or last character
            // switches the content between sections and results.
            searchField
                .padding(.horizontal, 13)
                .padding(.top, 4)
                .padding(.bottom, 14)

            if isSearching {
                SettingsSearchResultsList(searchText: searchText) { entry in
                    Button {
                        show(entry.route)
                    } label: {
                        SettingsSearchEntryLabel(entry: entry, showsChevron: false)
                            .lineLimit(1)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
            } else {
                SettingsSidebarSections(
                    selection: section,
                    isWindowActive: isWindowActive,
                    select: { show(SettingsRoute(section: $0)) },
                    showDebugSettings: {
                        show(SettingsRoute(section: .about))
                        showDebugSettings = true
                    }
                )
            }
        }
        .modifier(SettingsSidebarSurface())
        .background(WindowActiveReader(isActive: $isWindowActive))
    }

    @ViewBuilder
    private var searchField: some View {
        let field = HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search", text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)

        if #available(macCatalyst 26.0, *) {
            field.glassEffect(.regular, in: Capsule())
        } else {
            field.background(.quaternary, in: Capsule())
        }
    }

    private func show(_ route: SettingsRoute) {
        var newPath = NavigationPath()
        if let leaf = route.leaf { newPath.append(leaf) }
        section = route.section
        path = newPath
    }
}

/// The sections, selected the way a Mac sidebar selects: the whole row
/// rounded, filled with the accent under light content while the window is
/// active, and a neutral gray once it is not. About shows the logo and
/// project link in the detail pane instead of the sidebar.
private struct SettingsSidebarSections: View {
    let selection: SettingsSection
    let isWindowActive: Bool
    let select: (SettingsSection) -> Void
    let showDebugSettings: () -> Void
    @Environment(\.sheetThemeColors) private var colors

    /// A theme's accent is chosen to read as text and can be too pale to sit
    /// under white, so the fill is a deeper shade of it.
    private var accentFill: Color {
        colors?.accentColor.map { $0.mix(with: .black, by: 0.35) } ?? .accentColor
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(SettingsSection.allCases.filter(\.isAvailable)) { item in
                        row(for: item)
                    }
                    if selection != .about {
                        Spacer(minLength: 28)
                        SettingsBrandBlock(onTap: { select(.about) }, onLongPress: showDebugSettings)
                        SettingsOpenSourceFooter()
                            .padding(.horizontal, 12)
                            .padding(.bottom, 18)
                    }
                }
                .frame(minHeight: proxy.size.height, alignment: .top)
            }
        }
    }

    private func row(for item: SettingsSection) -> some View {
        let isSelected = item == selection
        let isFilled = isSelected && isWindowActive
        return Button {
            select(item)
        } label: {
            SettingsSectionRow(section: item)
                .foregroundStyle(isFilled ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .environment(\.backgroundProminence, isFilled ? .increased : .standard)
                .frame(maxWidth: .infinity, minHeight: 41, alignment: .leading)
                .padding(.horizontal, 9)
                .background(
                    isFilled ? accentFill : Color.primary.opacity(isSelected ? 0.1 : 0),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 13)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Whether the window is the active one, as its title bar shows it.
private struct WindowActiveReader: UIViewRepresentable {
    @Binding var isActive: Bool

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isHidden = true
        view.onChange = { isActive = $0 }
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {}

    final class ReaderView: UIView {
        var onChange: ((Bool) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            registerForTraitChanges([UITraitActiveAppearance.self]) { (view: ReaderView, _: UITraitCollection) in
                view.report()
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        private func report() {
            guard window != nil else { return }
            let isActive = traitCollection.activeAppearance == .active
            // Outside the SwiftUI update that may have moved this view.
            DispatchQueue.main.async { [weak self] in self?.onChange?(isActive) }
        }
    }
}

/// Gives the sidebar the raised tone of the detail's rows, so it reads as a
/// pane of its own beside the detail's background.
private struct SettingsSidebarSurface: ViewModifier {
    @Environment(\.sheetThemeColors) private var colors

    func body(content: Content) -> some View {
        let fill = colors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground)
        content
            .themedSurface(fill)
            .scrollContentBackground(.hidden)
            .background(fill.ignoresSafeArea())
    }
}

#endif
