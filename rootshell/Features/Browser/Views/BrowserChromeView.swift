//
//  BrowserChromeView.swift
//  rootshell
//
//  The browser pane's bar: back and forward, reload, the route chip, the
//  address field, the blocking shield and the page menu. Narrow panes (an
//  iPhone, a Duo's outer screen, a small split) fold the extras into the
//  menu; beside a Duo's side rail the rail carries the buttons and the bar
//  keeps the address.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import WebKit

struct BrowserChromeView: View {
    let pane: BrowserPaneView
    let model: BrowserPageModel
    let session: BrowserSession

    var body: some View {
        BrowserChromeContent(pane: pane, model: model, session: session)
            .browserThemed(pane)
    }
}

private struct BrowserChromeContent: View {
    let pane: BrowserPaneView
    @Bindable var model: BrowserPageModel
    let session: BrowserSession
    @Environment(\.browserChromeColors) private var colors
    @Environment(\.sheetThemeColors) private var sheetColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var scrollAnimation: Animation? { reduceMotion ? nil : .smooth(duration: 0.32) }
    private func labelFade(appearing: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.13).delay(appearing ? 0.13 : 0)
    }
    private var touchBar: Bool { model.chromeAtBottom }
    private var buttonSize: CGFloat { touchBar ? 44 : 30 }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < (touchBar ? 560 : 460)
            let rail = model.controlsInRail
            let editing = model.isEditingAddress
            let slim = model.chromeCollapsed
            VStack(spacing: 0) {
                if touchBar { progressBar.opacity(slim ? 0 : 1) }
                HStack(spacing: touchBar ? 8 : (compact ? 4 : 6)) {
                    if !rail && !editing {
                        HStack(spacing: 0) { navigationButtons(compact: compact) }
                            .browserGlass(touchBar, surface: colors.bar)
                            .browserSideControl(hidden: slim)
                        if !touchBar { routeChip(compact: compact) }
                    }
                    addressField
                    if editing {
                        BrowserChromeButton(symbol: "xmark", label: String(localized: "Cancel", comment: "Button"),
                                            size: buttonSize) { pane.cancelAddressEditing() }
                            .browserGlass(touchBar, surface: colors.bar)
                    } else if !rail {
                        if !compact {
                            shieldButton.browserGlass(touchBar, surface: colors.bar)
                                .browserSideControl(hidden: slim)
                        }
                        Menu {
                            BrowserPageMenuItems(pane: pane, model: model, session: session, compact: compact)
                        } label: {
                            Image(systemName: touchBar ? "ellipsis" : "ellipsis.circle")
                                .font(.system(size: touchBar ? 18 : 15, weight: .medium))
                                .frame(width: buttonSize, height: buttonSize)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .browserGlass(touchBar, surface: colors.bar)
                        .browserSideControl(hidden: slim)
                        .accessibilityLabel(String(localized: "Page Menu", comment: "Browser button"))
                    }
                }
                .padding(.horizontal, touchBar ? 12 : 8)
                .frame(height: (touchBar ? BrowserPaneView.bottomBarHeight : BrowserPaneView.topBarHeight) - 2)
                if !touchBar { progressBar }
            }
            // Keep one glass surface and animate its bounds, including when
            // a gesture reverses before the previous transition has finished.
            .offset(y: slim ? (BrowserPaneView.bottomBarHeight - BrowserPaneView.slimBarHeight) / 2 : 0)
            .animation(scrollAnimation, value: slim)
        }
        .background {
            if !touchBar {
                colors.bar
            } else if model.visibleOverlay != nil {
                colors.page
            } else {
                Group {
                    if reduceTransparency {
                        colors.page
                    } else {
                        LinearGradient(colors: [.clear, colors.page.opacity(0.48)], startPoint: .top, endPoint: .bottom)
                    }
                }
                .opacity(model.chromeCollapsed ? 0 : 1)
                .animation(scrollAnimation, value: model.chromeCollapsed)
            }
        }
        .popover(isPresented: $model.showsRoute) {
            BrowserRouteSheet(pane: pane, model: model, onShowLog: { model.showsRoute = false; model.sheet = .log })
                .frame(idealWidth: 380, idealHeight: 560)
                .themedSubSheet(sheetColors)
                .presentationCompactAdaptation(.sheet)
        }
        .popover(isPresented: $model.showsShield) {
            BrowserShieldView(pane: pane, session: session)
                .frame(idealWidth: 360, idealHeight: 480)
                .themedSubSheet(sheetColors)
                .presentationCompactAdaptation(.sheet)
        }
        .sheet(item: $model.sheet) { sheet in
            Group {
                switch sheet {
                case .log: BrowserConnectionLogView(session: session)
                case .library: BrowserLibraryView(pane: pane)
                case .downloads: BrowserDownloadsView(model: model)
                }
            }
            .themedSubSheet(sheetColors)
        }
        .alert(String(localized: "Custom User Agent", comment: "Browser alert title"), isPresented: $model.showsCustomAgent) {
            TextField("Mozilla/5.0 …", text: $model.customAgentText)
            Button(String(localized: "Cancel", comment: "Button"), role: .cancel) {}
            Button(String(localized: "Use", comment: "Button")) {
                session.userAgent = .custom(model.customAgentText)
                pane.applySessionSettings()
            }
        }
    }

    // MARK: - Pieces

    @ViewBuilder
    private func navigationButtons(compact: Bool) -> some View {
        BrowserChromeButton(symbol: "chevron.backward", label: String(localized: "Back", comment: "Browser button"),
                            size: buttonSize, enabled: model.canGoBack) { pane.goBack() }
            .contextMenu { BrowserHistoryMenu(pane: pane, back: true) }
        if !compact {
            BrowserChromeButton(symbol: "chevron.forward", label: String(localized: "Forward", comment: "Browser button"),
                                size: buttonSize, enabled: model.canGoForward) { pane.goForward() }
                .contextMenu { BrowserHistoryMenu(pane: pane, back: false) }
        }
    }

    private func routeChip(compact: Bool) -> some View {
        Button {
            model.showsRoute = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: session.route.iconName)
                    .font(.system(size: 12, weight: .semibold))
                if !compact {
                    Text(session.routeLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(BrowserRouteTint.color(for: session, colors: colors))
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(BrowserRouteTint.color(for: session, colors: colors).opacity(0.16), in: Capsule())
            .frame(minWidth: buttonSize, minHeight: buttonSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Route: \(session.routeLabel)", comment: "Browser route chip accessibility label"))
    }

    private var addressSurface: some View {
        let slim = model.chromeCollapsed
        return Text(BrowserAddressBar.compactHost(model.url))
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(colors.text)
            .padding(.horizontal, 11)
            .frame(maxWidth: 164)
            .fixedSize(horizontal: true, vertical: false)
            .opacity(slim ? 1 : 0)
            .animation(labelFade(appearing: slim), value: slim)
            .frame(maxWidth: slim ? nil : .infinity)
            .frame(height: slim ? 24 : 46)
            .browserGlass(true, surface: colors.bar)
            .accessibilityHidden(true)
    }

    private var securitySymbol: String {
        model.isSecure ? "lock.fill" : (model.url?.scheme == "http" ? "lock.open" : "globe")
    }

    private var addressField: some View {
        let editing = model.isEditingAddress
        let slim = model.chromeCollapsed
        let showsRoute = touchBar && !model.controlsInRail && !editing
        let showsReload = !editing && !model.controlsInRail && (model.isLoading || model.url != nil)
        return HStack(spacing: 0) {
            if showsRoute { routeChip(compact: true) }
            HStack(spacing: 5) {
                if !editing && (!showsRoute || model.url != nil) {
                    Image(systemName: securitySymbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(colors.text.opacity(0.8))
                }
                BrowserAddressEditor(pane: pane, model: model)
                    .frame(maxWidth: .infinity)
            }
            .padding(.leading, showsRoute ? 0 : 12)
            .padding(.trailing, showsReload ? 0 : 10)
            .frame(height: touchBar ? 46 : 32)
            .contentShape(Rectangle())
            .overlay {
                // One initial tap selects the full URL. Subsequent taps go
                // straight to UIKit for caret placement and text selection.
                if !editing {
                    Button { pane.requestAddressFocus() } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                }
            }
            if showsReload {
                Button {
                    model.isLoading ? pane.stopLoading() : pane.reload()
                } label: {
                    Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: touchBar ? 16 : 12, weight: .medium))
                        .foregroundStyle(colors.text.opacity(0.9))
                        .frame(width: buttonSize, height: buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isLoading
                    ? String(localized: "Stop", comment: "Browser button")
                    : String(localized: "Reload", comment: "Browser button"))
            }
        }
        .opacity(slim ? 0 : 1)
        .animation(labelFade(appearing: !slim), value: slim)
        .accessibilityHidden(slim)
        .allowsHitTesting(!slim)
        .background {
            if touchBar {
                addressSurface
            } else {
                RoundedRectangle(cornerRadius: 9).fill(colors.field)
            }
        }
        .overlay {
            if slim {
                Button { pane.expandChrome() } label: {
                    Color.clear.contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.addressText)
                .accessibilityHint(String(localized: "Show browser controls", comment: "Collapsed browser address bar"))
            }
        }
    }

    private var shieldButton: some View {
        Button {
            model.showsShield = true
        } label: {
            HStack(spacing: 2) {
                Image(systemName: BrowserShieldIcon.name(for: session))
                if session.blocksContent, session.blockedCount > 0 {
                    Text("\(session.blockedCount)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
                }
            }
            .font(.system(size: 14))
            .foregroundStyle(session.blocksContent && !session.blockingPaused ? colors.accent : .secondary)
            .frame(minWidth: buttonSize, minHeight: buttonSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Content Blocking", comment: "Browser button"))
    }

    private var progressBar: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(colors.accent)
                .frame(width: proxy.size.width * model.progress)
                .opacity(model.isLoading ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: model.progress)
        }
        .frame(height: 2)
    }
}

private extension View {
    func browserSideControl(hidden: Bool) -> some View {
        scaleEffect(hidden ? 0.72 : 1)
            .opacity(hidden ? 0 : 1)
            .accessibilityHidden(hidden)
            .allowsHitTesting(!hidden)
    }

    // Only the background changes when a split resizes. Switching the
    // editor's parent view would remove the active responder.
    func browserGlass(_ enabled: Bool, surface: Color) -> some View {
        background {
            if enabled {
                #if !os(visionOS)
                if #available(iOS 26.0, *) {
                    // The page can have the opposite appearance to the tab.
                    // Keep the theme's foreground legible over either extreme.
                    Capsule().fill(surface.opacity(0.58))
                        .glassEffect(.regular, in: Capsule())
                } else {
                    Capsule().fill(.regularMaterial).overlay { Capsule().fill(surface.opacity(0.4)) }
                }
                #endif
            }
        }
    }
}

/// Keep one native responder for the lifetime of the bar. UIKit owns the
/// selection, marked text and clear button throughout an edit.
private struct BrowserAddressEditor: UIViewRepresentable {
    let pane: BrowserPaneView
    let model: BrowserPageModel
    @Environment(\.browserChromeColors) private var colors

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = String(localized: "Search or enter address", comment: "Browser address field placeholder")
        field.accessibilityLabel = String(localized: "Address", comment: "Browser address field placeholder")
        field.keyboardType = .webSearch
        field.textContentType = .URL
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.returnKeyType = .go
        field.clearButtonMode = .whileEditing
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pane.attachAddressField(field)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        let size: CGFloat = model.chromeAtBottom ? 17 : 14
        if field.font?.pointSize != size { field.font = .systemFont(ofSize: size) }
        let tint = UIColor(colors.accent)
        let text = UIColor(colors.text)
        if field.tintColor != tint { field.tintColor = tint }
        if field.textColor != text { field.textColor = text }
        // Observe the model even while focused so cancellation and same-URL
        // submissions refresh the host without needing another WebKit event.
        guard !model.isEditingAddress, !field.isFirstResponder else { return }
        field.textAlignment = .center
        if field.text != model.addressText { field.text = model.addressText }
    }
}

/// An icon button sized for touch in the bar.
struct BrowserChromeButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size >= 44 ? 18 : 15, weight: .medium))
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.4))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

struct BrowserHistoryMenu: View {
    let pane: BrowserPaneView
    let back: Bool

    var body: some View {
        let list = pane.webView?.backForwardList
        let items = (back ? list?.backList.reversed() : list?.forwardList) ?? []
        ForEach(Array(items.prefix(15).enumerated()), id: \.offset) { _, item in
            Button(item.title?.isEmpty == false ? item.title! : item.url.absoluteString) { pane.go(to: item) }
        }
    }
}

enum BrowserRouteTint {
    static func color(for session: BrowserSession, colors: BrowserChromeColors) -> Color {
        switch session.status {
        case .unavailable: return colors.failure
        case .connecting: return .orange
        default: return session.route.isAutomatic ? .secondary : colors.accent
        }
    }
}

enum BrowserShieldIcon {
    static func name(for session: BrowserSession) -> String {
        guard session.blocksContent else { return "shield.slash" }
        return session.blockingPaused ? "shield" : "shield.lefthalf.filled"
    }
}

/// The page menu's items, shared by the bar's menu and the Duo rail's.
struct BrowserPageMenuItems: View {
    let pane: BrowserPaneView
    @Bindable var model: BrowserPageModel
    let session: BrowserSession
    var compact: Bool
    var offersWideView = false
    @State private var history = BrowserHistory.shared

    var body: some View {
        if UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs {
            Section {
                Button {
                    if let text = UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string {
                        pane.submitAddress(text)
                    }
                } label: { Label(String(localized: "Paste and Go", comment: "Browser menu"), systemImage: "doc.on.clipboard") }
            }
        }
        Section {
            Button { postNewPage(.tab) } label: { Label(String(localized: "New Browser Tab", comment: "Browser menu"), systemImage: "plus.square.on.square") }
            Button { postNewPage(.privateTab) } label: { Label(String(localized: "New Private Tab", comment: "Browser menu"), systemImage: "eye.slash") }
            // A tab a multiplexer lays out takes no local panes; those would open as tabs.
            if let url = model.url, LocalFloatingPanes.tab(of: pane).map(LocalFloatingPanes.holds) == true {
                Button { pane.open(url, placement: .split(.right)) } label: { Label(String(localized: "Open in Split", comment: "Browser menu"), systemImage: "rectangle.split.2x1") }
                Button { pane.open(url, placement: .floating) } label: { Label(String(localized: "Open in Floating Pane", comment: "Browser menu"), systemImage: "macwindow.badge.plus") }
            }
        }
        if compact || offersWideView {
            Section {
                if offersWideView {
                    BrowserWideViewButton(pane: pane)
                }
                if compact {
                    Button { pane.goForward() } label: { Label(String(localized: "Forward", comment: "Browser button"), systemImage: "chevron.forward") }
                        .disabled(!model.canGoForward)
                    Button { pane.reload() } label: { Label(String(localized: "Reload", comment: "Browser button"), systemImage: "arrow.clockwise") }
                }
                Button { model.showsShield = true } label: {
                    Label(String(localized: "Content Blocking (\(session.blockedCount))", comment: "Browser menu"),
                          systemImage: BrowserShieldIcon.name(for: session))
                }
            }
        }
        Section {
            Button { pane.presentFind() } label: { Label(String(localized: "Find on Page", comment: "Browser menu"), systemImage: "magnifyingglass") }
            Menu {
                Button { pane.stepZoom(1) } label: { Label(String(localized: "Zoom In", comment: "Browser menu"), systemImage: "plus.magnifyingglass") }
                Button { pane.stepZoom(-1) } label: { Label(String(localized: "Zoom Out", comment: "Browser menu"), systemImage: "minus.magnifyingglass") }
                Button { pane.setZoom(1) } label: { Text(String(localized: "Actual Size", comment: "Browser menu")) }
            } label: {
                Label(String(localized: "Zoom (\(Int((model.pageZoom * 100).rounded()))%)", comment: "Browser menu"), systemImage: "textformat.size")
            }
            Toggle(isOn: Binding(get: { session.requestsDesktopSite }, set: { session.requestsDesktopSite = $0; pane.applySessionSettings() })) {
                Label(String(localized: "Request Desktop Site", comment: "Browser menu"), systemImage: "desktopcomputer")
            }
            Menu {
                Picker(selection: Binding(get: { session.userAgent.storageValue }, set: { value in
                    session.userAgent = BrowserUserAgent(storageValue: value)
                    pane.applySessionSettings()
                })) {
                    ForEach(BrowserUserAgent.presets) { preset in
                        Text(preset.displayName).tag(preset.storageValue)
                    }
                    if case .custom = session.userAgent {
                        Text(session.userAgent.displayName).tag(session.userAgent.storageValue)
                    }
                } label: { EmptyView() }
                .pickerStyle(.inline)
                Button(String(localized: "Custom…", comment: "Browser menu")) {
                    if case .custom(let value) = session.userAgent { model.customAgentText = value }
                    model.showsCustomAgent = true
                }
            } label: {
                Label(String(localized: "User Agent: \(session.userAgent.displayName)", comment: "Browser menu"), systemImage: "person.text.rectangle")
            }
            Toggle(isOn: Binding(get: { session.javaScriptEnabled }, set: { session.javaScriptEnabled = $0; pane.applySessionSettings() })) {
                Label(String(localized: "JavaScript", comment: "Browser menu"), systemImage: "curlybraces")
            }
        }
        if let url = model.url {
            Section {
                Button {
                    history.toggleBookmark(url: url, title: model.title)
                } label: {
                    Label(history.isBookmarked(url) ? String(localized: "Remove Bookmark", comment: "Browser menu") : String(localized: "Add Bookmark", comment: "Browser menu"),
                          systemImage: history.isBookmarked(url) ? "bookmark.slash" : "bookmark")
                }
                Button { pane.share(url) } label: { Label(String(localized: "Share…", comment: "Browser menu"), systemImage: "square.and.arrow.up") }
                Button { UIPasteboard.general.url = url } label: { Label(String(localized: "Copy Link", comment: "Browser menu"), systemImage: "link") }
                Button { UIApplication.shared.open(url) } label: { Label(String(localized: "Open in Default Browser", comment: "Browser menu"), systemImage: "safari") }
            }
        }
        Section {
            Button { model.sheet = .library } label: { Label(String(localized: "Bookmarks & History", comment: "Browser menu"), systemImage: "book") }
            if !model.downloads.isEmpty {
                Button { model.sheet = .downloads } label: { Label(String(localized: "Downloads", comment: "Browser menu"), systemImage: "arrow.down.circle") }
            }
            Button { model.sheet = .log } label: { Label(String(localized: "Connection Log", comment: "Browser menu"), systemImage: "list.bullet.rectangle") }
            if session.profileID != nil {
                Button { session.saveToProfile() } label: { Label(String(localized: "Save Settings to Profile", comment: "Browser menu"), systemImage: "square.and.arrow.down") }
            }
            Button(role: .destructive) {
                Task { await session.clearWebsiteData(); pane.reload() }
            } label: { Label(String(localized: "Clear Website Data", comment: "Browser menu"), systemImage: "trash") }
        }
        if pane.canPerformFloatingAction(#selector(SplitPaneView.menuFloatPane(_:))) == true {
            Section {
                Button { pane.menuFloatPane(nil) } label: {
                    Label(pane.paneFloatingContext?.controller.floatingLayer(ofPane: pane) == nil
                          ? String(localized: "Float Pane", comment: "Floating panes: float a pane over the layout")
                          : String(localized: "Dock Pane", comment: "Floating panes: put a floating pane back into the layout"),
                          systemImage: "rectangle.on.rectangle")
                }
            }
        }
        Section {
            Button { pane.closePage() } label: {
                Label(String(localized: "Close Page", comment: "Browser menu: close this browser pane"), systemImage: "xmark")
            }
        }
    }

    private func postNewPage(_ kind: BrowserPageRequest.Kind) {
        NotificationCenter.default.post(name: .newBrowserPage, object: pane,
                                        userInfo: [BrowserPageRequest.userInfoKey: BrowserPageRequest(kind: kind)])
    }
}

private struct BrowserWideViewButton: View {
    let pane: BrowserPaneView

    var body: some View {
        Button { pane.wideViewEnabled.toggle() } label: {
            Label(pane.wideViewEnabled
                  ? String(localized: "Use Standard Width", comment: "Duo browser rail button")
                  : String(localized: "Use Wide View", comment: "Duo browser rail button"),
                  systemImage: pane.wideViewEnabled ? "arrow.down.right.and.arrow.up.left" : "arrow.left.and.right")
        }
        .disabled(pane.model.url?.host() == nil)
    }
}

/// The Duo side rail's browser controls, in place of the bar's buttons.
@available(iOS 27.1, *)
struct BrowserRailItems: ToolbarContent {
    let pane: BrowserPaneView
    let offersWideView: Bool
    @Environment(\.browserChromeColors) private var colors

    var body: some ToolbarContent {
        let model = pane.model
        let session = pane.session
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button { pane.goBack() } label: { Label(String(localized: "Back", comment: "Browser button"), systemImage: "chevron.backward") }
                .labelStyle(.iconOnly)
                .disabled(!model.canGoBack)
                .onAppear { model.controlsInRail = true }
                .onDisappear { model.controlsInRail = false }
                // A new focused page is a new item, so the old page gets its
                // buttons back and the new one hands them to the rail.
                .id(ObjectIdentifier(pane))
        }
        .visibilityPriority(.high)
        ToolbarItem(placement: .topBarTrailing) {
            Button { pane.goForward() } label: { Label(String(localized: "Forward", comment: "Browser button"), systemImage: "chevron.forward") }
                .labelStyle(.iconOnly)
                .disabled(!model.canGoForward)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { model.isLoading ? pane.stopLoading() : pane.reload() } label: {
                Label(model.isLoading ? String(localized: "Stop", comment: "Browser button") : String(localized: "Reload", comment: "Browser button"),
                      systemImage: model.isLoading ? "xmark" : "arrow.clockwise")
            }
            .labelStyle(.iconOnly)
        }
        .visibilityPriority(.high)
        ToolbarItem(placement: .topBarTrailing) {
            Button { model.showsRoute = true } label: {
                Label(String(localized: "Route: \(BrowserSession.label(for: model.route))", comment: "Browser route chip accessibility label"), systemImage: model.route.iconName)
            }
            .labelStyle(.iconOnly)
            .tint(BrowserRouteTint.color(for: session, colors: colors))
        }
        ToolbarItem(placement: .topBarTrailing) {
            if offersWideView {
                BrowserWideViewButton(pane: pane).labelStyle(.iconOnly)
            } else {
                Button { model.showsShield = true } label: {
                    Label(String(localized: "Content Blocking", comment: "Browser button"), systemImage: BrowserShieldIcon.name(for: session))
                }
                .labelStyle(.iconOnly)
            }
        }
        .visibilityPriority(offersWideView ? .high : .automatic)
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                BrowserPageMenuItems(pane: pane, model: model, session: session, compact: false, offersWideView: offersWideView)
            } label: {
                Label(String(localized: "Page Menu", comment: "Browser button"), systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
        }
    }
}
