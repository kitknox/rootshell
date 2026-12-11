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
    @FocusState private var addressFocused: Bool
    @State private var addressSelection: TextSelection?

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 460
            let rail = model.controlsInRail
            VStack(spacing: 0) {
                if model.chromeAtBottom { progressBar }
                HStack(spacing: compact ? 4 : 6) {
                    if !rail { navigationButtons(compact: compact) }
                    if !rail { routeChip(compact: compact) }
                    addressField
                    if !compact && !rail { shieldButton }
                    if !rail {
                        Menu {
                            BrowserPageMenuItems(pane: pane, model: model, session: session, compact: compact)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 15))
                                .frame(minWidth: 30, minHeight: 30)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Page Menu", comment: "Browser button"))
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: BrowserPaneView.chromeHeight - 2)
                if !model.chromeAtBottom { progressBar }
            }
            .background(colors.bar.ignoresSafeArea())
        }
        .onChange(of: model.focusAddressRequest) { _, _ in
            model.addressFocusIntent = true
            if addressFocused { selectAllAddress() } else { addressFocused = true }
        }
        .onChange(of: addressFocused) { _, focused in
            if focused {
                model.addressFocusIntent = true
                // Back from another app or window: the edit goes on as it was.
                guard !model.isEditingAddress else { return }
                model.isEditingAddress = true
                // Editing shows the whole address, selected, as browsers do.
                if let url = model.url { model.addressText = url.absoluteString }
                selectAllAddress()
                pane.setOverlay(.suggestions)
            } else {
                // Return ends editing before onSubmit runs; restore after it.
                DispatchQueue.main.async {
                    guard !addressFocused, model.isEditingAddress else { return }
                    // The app or window going away isn't the user leaving the field.
                    guard pane.holdsActiveWindow else { return }
                    endAddressEditing()
                }
            }
        }
        .popover(isPresented: $model.showsRoute) {
            BrowserRouteSheet(pane: pane, model: model, onShowLog: { model.showsRoute = false; model.sheet = .log })
                .frame(idealWidth: 380, idealHeight: 560)
                .browserThemed(pane)
                .presentationCompactAdaptation(.sheet)
        }
        .popover(isPresented: $model.showsShield) {
            BrowserShieldView(pane: pane, session: session)
                .frame(idealWidth: 360, idealHeight: 480)
                .browserThemed(pane)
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
            .browserThemed(pane)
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
                            enabled: model.canGoBack) { pane.goBack() }
            .contextMenu { BrowserHistoryMenu(pane: pane, back: true) }
        if !compact {
            BrowserChromeButton(symbol: "chevron.forward", label: String(localized: "Forward", comment: "Browser button"),
                                enabled: model.canGoForward) { pane.goForward() }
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
            .foregroundStyle(BrowserRouteTint.color(for: session))
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(BrowserRouteTint.color(for: session).opacity(0.16), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Route: \(session.routeLabel)", comment: "Browser route chip accessibility label"))
    }

    private var addressField: some View {
        HStack(spacing: 6) {
            if !addressFocused {
                Image(systemName: model.isSecure ? "lock.fill" : (model.url?.scheme == "http" ? "lock.open" : "globe"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            TextField(BrowserDestinationPolicy.current.allowsSearch
                      ? String(localized: "Search or enter address", comment: "Browser address field placeholder")
                      : String(localized: "Enter address", comment: "Browser address field placeholder"),
                      text: $model.addressText, selection: $addressSelection)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .multilineTextAlignment(addressFocused ? .leading : .center)
                .keyboardType(.webSearch)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($addressFocused)
                .onSubmit { pane.submitAddress(model.addressText) }
                .onKeyPress(.escape) {
                    // Escape gives the page back its address and the keyboard.
                    addressFocused = false
                    endAddressEditing()
                    pane.focusWebView()
                    return .handled
                }
                .accessibilityLabel(String(localized: "Address", comment: "Browser address field placeholder"))
                // While not editing the bar is one tap target, so a tap can't
                // drop a caret that undoes the select-all.
                .allowsHitTesting(addressFocused)
            if addressFocused, !model.addressText.isEmpty {
                Button {
                    model.addressText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Clear", comment: "Browser button"))
            } else if !addressFocused, !model.controlsInRail, model.isLoading || model.url != nil {
                Button {
                    model.isLoading ? pane.stopLoading() : pane.reload()
                } label: {
                    Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isLoading
                    ? String(localized: "Stop", comment: "Browser button")
                    : String(localized: "Reload", comment: "Browser button"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(colors.field, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onTapGesture {
            guard !addressFocused else { return }
            // Before SwiftUI moves focus, so a pane-focus pass can't hand
            // the keyboard to the page in between.
            model.addressFocusIntent = true
            addressFocused = true
        }
        .frame(maxWidth: .infinity)
    }

    private func endAddressEditing() {
        model.isEditingAddress = false
        model.addressFocusIntent = false
        if case .suggestions = model.overlay { pane.setOverlay(model.url == nil ? .start : nil) }
        if let url = model.url { model.addressText = BrowserPaneView.displayAddress(url) }
    }

    /// The whole address, so typing replaces it.
    private func selectAllAddress() {
        DispatchQueue.main.async {
            let text = model.addressText
            addressSelection = TextSelection(range: text.startIndex..<text.endIndex)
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
            .foregroundStyle(session.blocksContent && !session.blockingPaused ? Color.accentColor : .secondary)
            .frame(minWidth: 30, minHeight: 30)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Content Blocking", comment: "Browser button"))
    }

    private var progressBar: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: proxy.size.width * model.progress)
                .opacity(model.isLoading ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: model.progress)
        }
        .frame(height: 2)
    }
}

/// An icon button sized for touch in the bar.
struct BrowserChromeButton: View {
    let symbol: String
    let label: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(minWidth: 30, minHeight: 30)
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
    static func color(for session: BrowserSession) -> Color {
        switch session.status {
        case .unavailable: return .red
        case .connecting: return .orange
        default: return session.route.isAutomatic ? .secondary : .accentColor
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
        if compact {
            Section {
                Button { pane.goForward() } label: { Label(String(localized: "Forward", comment: "Browser button"), systemImage: "chevron.forward") }
                    .disabled(!model.canGoForward)
                Button { pane.reload() } label: { Label(String(localized: "Reload", comment: "Browser button"), systemImage: "arrow.clockwise") }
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

/// The Duo side rail's browser controls, in place of the bar's buttons.
@available(iOS 27.1, *)
struct BrowserRailItems: ToolbarContent {
    let pane: BrowserPaneView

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
            .tint(BrowserRouteTint.color(for: session))
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { model.showsShield = true } label: {
                Label(String(localized: "Content Blocking", comment: "Browser button"), systemImage: BrowserShieldIcon.name(for: session))
            }
            .labelStyle(.iconOnly)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                BrowserPageMenuItems(pane: pane, model: model, session: session, compact: false)
            } label: {
                Label(String(localized: "Page Menu", comment: "Browser button"), systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
        }
    }
}
