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

    var isPresenter = false

    var body: some View {
        // Only one editor and one set of sheet presenters own the pane at a time.
        if model.usesPresenterControls == isPresenter {
            let chrome = BrowserChromeContent(pane: pane, model: model, session: session)
            // The presenter themes the address and preview controls together.
            if isPresenter { chrome } else { chrome.browserThemed(pane) }
        }
    }
}

private struct BrowserChromeContent: View {
    let pane: BrowserPaneView
    @Bindable var model: BrowserPageModel
    let session: BrowserSession
    @Environment(\.browserChromeColors) private var colors
    @Environment(\.sheetThemeColors) private var sheetColors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var scrollAnimation: Animation? { reduceMotion ? nil : .smooth(duration: 0.32) }
    private func labelFade(appearing: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.13).delay(appearing ? 0.13 : 0)
    }
    private var atBottom: Bool { model.chromeAtBottom }
    private let buttonSize: CGFloat = 44
    private let fieldHeight: CGFloat = 46

    var body: some View {
        GeometryReader { proxy in
            let layout = BrowserBarLayout(width: proxy.size.width, atBottom: atBottom)
            let rail = model.controlsInRail
            let editing = model.isEditingAddress
            let slim = model.chromeCollapsed
            VStack(spacing: 0) {
                if atBottom { progressBar.opacity(slim ? 0 : 1) }
                HStack(spacing: atBottom || layout.showsForwardAndShield ? 8 : 4) {
                    if !rail && !editing {
                        HStack(spacing: 0) { navigationButtons(showForward: layout.showsForwardAndShield) }
                            .browserGlass(surface: colors.bar)
                            .browserSideControl(hidden: slim)
                    }
                    addressField(layout: layout)
                    if editing {
                        cancelButton
                    } else if rail && model.usesPresenterControls {
                        shieldButton.browserGlass(surface: colors.bar)
                    } else if !rail {
                        if layout.showsForwardAndShield {
                            shieldButton.browserGlass(surface: colors.bar)
                                .browserSideControl(hidden: slim)
                        }
                        BrowserPageMenu(pane: pane, layout: layout) {
                            Image(systemName: atBottom ? "ellipsis" : "ellipsis.circle")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(colors.text)
                                .frame(width: buttonSize, height: buttonSize)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .browserGlass(surface: colors.bar)
                        .browserSideControl(hidden: slim)
                        .browserControlLabel(String(localized: "Page Menu", comment: "Browser button"))
                    }
                }
                .padding(.horizontal, atBottom ? 12 : 8)
                .frame(height: BrowserPaneView.barHeight - 2)
                if !atBottom { progressBar.opacity(slim ? 0 : 1) }
            }
            // Keep one glass surface and animate its bounds, including when
            // a gesture reverses before the previous transition has finished.
            .offset(y: slim ? (atBottom ? 1 : -1) * (BrowserPaneView.barHeight - BrowserPaneView.slimBarHeight) / 2 : 0)
            .animation(scrollAnimation, value: slim)
        }
        .background {
            if model.usesPresenterControls {
                // The controls sit below the page, so there is no page content to fade.
                Color.clear
            } else if model.visibleOverlay != nil {
                colors.page
            } else if reduceTransparency {
                colors.page
                    .frame(height: model.chromeCollapsed && !atBottom ? BrowserPaneView.slimBarHeight : nil)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .opacity(model.chromeCollapsed && atBottom ? 0 : 1)
                    .animation(scrollAnimation, value: model.chromeCollapsed)
            } else {
                LinearGradient(colors: [colors.page.opacity(0.48), .clear],
                               startPoint: atBottom ? .bottom : .top,
                               endPoint: atBottom ? .top : .bottom)
                    .opacity(model.chromeCollapsed ? 0 : 1)
                    .animation(scrollAnimation, value: model.chromeCollapsed)
            }
        }
        .popover(isPresented: $model.showsRoute) {
            BrowserRouteSheet(pane: pane, model: model, onShowLog: { model.showsRoute = false; model.sheet = .log })
                .frame(idealWidth: 380, idealHeight: 560)
                .themedSubSheet(sheetColors, fallbackScheme: colorScheme)
                .presentationCompactAdaptation(.sheet)
                .presentationDetents([.medium, .large])
        }
        .popover(isPresented: $model.showsShield) {
            BrowserShieldView(pane: pane, session: session)
                .frame(idealWidth: 360, idealHeight: 480)
                .themedSubSheet(sheetColors, fallbackScheme: colorScheme)
                .presentationCompactAdaptation(.sheet)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $model.sheet) { sheet in
            Group {
                switch sheet {
                case .log: BrowserConnectionLogView(session: session)
                case .library: BrowserLibraryView(pane: pane)
                case .downloads: BrowserDownloadsView(model: model)
                }
            }
            .themedSubSheet(sheetColors, fallbackScheme: colorScheme)
        }
        .alert(String(localized: "Custom User Agent", comment: "Browser alert title"), isPresented: $model.showsCustomAgent) {
            TextField("Mozilla/5.0 …", text: $model.customAgentText)
            Button(String(localized: "Cancel", comment: "Button"), role: .cancel) {}
            Button(String(localized: "Use", comment: "Button")) {
                session.userAgent = .custom(model.customAgentText)
                pane.applySessionSettings()
            }
        }
        .alert(String(localized: "Clear Website Data?", comment: "Browser alert title"), isPresented: $model.showsClearDataConfirm) {
            Button(String(localized: "Cancel", comment: "Button"), role: .cancel) {}
            Button(String(localized: "Clear", comment: "Button"), role: .destructive) {
                let session = pane.session
                Task { await session.clearWebsiteData(); pane.reload() }
            }
        } message: {
            Text(String(localized: "Removes cookies, site storage and cached files for every page that shares this page's website data. You'll be signed out of those sites.",
                        comment: "Browser clear website data confirmation"))
        }
    }

    // MARK: - Pieces

    @ViewBuilder
    private var cancelButton: some View {
        let label = String(localized: "Cancel", comment: "Button")
        if atBottom {
            BrowserChromeButton(symbol: "xmark", label: label, size: buttonSize) { pane.cancelAddressEditing() }
                .browserGlass(surface: colors.bar)
        } else {
            // Distinguish cancelling the edit from clearing the field.
            Button { pane.cancelAddressEditing() } label: {
                Text(label)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(minWidth: buttonSize, minHeight: buttonSize)
                    .contentShape(Rectangle())
            }
            .browserGlass(surface: colors.bar)
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect(.highlight)
        }
    }

    @ViewBuilder
    private func navigationButtons(showForward: Bool) -> some View {
        BrowserChromeButton(symbol: "chevron.backward", label: String(localized: "Back", comment: "Browser button"),
                            size: buttonSize, enabled: model.canGoBack) { pane.goBack() }
            .contextMenu { BrowserHistoryMenu(pane: pane, back: true) }
        if showForward {
            BrowserChromeButton(symbol: "chevron.forward", label: String(localized: "Forward", comment: "Browser button"),
                                size: buttonSize, enabled: model.canGoForward) { pane.goForward() }
                .contextMenu { BrowserHistoryMenu(pane: pane, back: false) }
        }
    }

    private func routeChip(showLabel: Bool) -> some View {
        Button {
            model.showsRoute = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: session.route.iconName)
                    .font(.system(size: atBottom ? 12 : 15, weight: .semibold))
                if showLabel {
                    Text(session.routeLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: 128)
                }
            }
            .foregroundStyle(BrowserRouteTint.color(for: session, colors: colors))
            .padding(.horizontal, 7)
            .frame(height: atBottom ? 26 : 32)
            .fixedSize(horizontal: true, vertical: false)
            .background(BrowserRouteTint.color(for: session, colors: colors).opacity(0.16), in: Capsule())
            .padding(.horizontal, showLabel ? 7 : 0)
            .frame(minWidth: buttonSize, minHeight: buttonSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .browserControlLabel(String(localized: "Route: \(session.routeLabel)", comment: "Browser route chip accessibility label"))
    }

    private var addressSurface: some View {
        let slim = model.chromeCollapsed
        let host = atBottom ? BrowserAddressBar.compactHost(model.url) : model.addressText
        return Text(host)
            .font((atBottom ? Font.caption : .subheadline).weight(.medium))
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(colors.text)
            .padding(.horizontal, 11)
            .frame(maxWidth: atBottom ? 164 : nil)
            .fixedSize(horizontal: atBottom, vertical: false)
            .opacity(slim ? 1 : 0)
            .animation(labelFade(appearing: slim), value: slim)
            .frame(maxWidth: slim ? nil : .infinity)
            .frame(height: slim ? (atBottom ? 24 : 28) : fieldHeight)
            .browserGlass(surface: colors.bar)
            .overlay {
                if !atBottom && model.isEditingAddress {
                    Capsule().strokeBorder(colors.accent, lineWidth: 2)
                }
            }
            .accessibilityHidden(true)
    }

    private var securitySymbol: String {
        model.isSecure ? "lock.fill" : (model.url?.scheme == "http" ? "lock.open" : "globe")
    }

    private func addressField(layout: BrowserBarLayout) -> some View {
        let editing = model.isEditingAddress
        let slim = model.chromeCollapsed
        let showsRoute = layout.showsRouteAndReload && (!model.controlsInRail || model.usesPresenterControls) && !editing
        let showsReload = showsRoute && !model.controlsInRail && (model.isLoading || model.url != nil)
        return HStack(spacing: 0) {
            if showsRoute { routeChip(showLabel: layout.showsRouteLabel) }
            HStack(spacing: 5) {
                if !editing && (!showsRoute || model.url != nil) {
                    Image(systemName: securitySymbol)
                        .font(.system(size: atBottom ? 11 : 13, weight: .medium))
                        .foregroundStyle(colors.text.opacity(0.8))
                }
                BrowserAddressEditor(pane: pane, model: model)
                    .frame(maxWidth: editing ? .infinity : nil)
            }
            .frame(maxWidth: .infinity)
            .padding(.leading, showsRoute ? 0 : (editing && !atBottom ? 18 : 12))
            .padding(.trailing, showsReload ? 0 : 10)
            .frame(height: fieldHeight)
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
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(colors.text.opacity(0.9))
                        .frame(width: buttonSize, height: buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .browserControlLabel(model.isLoading
                    ? String(localized: "Stop", comment: "Browser button")
                    : String(localized: "Reload", comment: "Browser button"))
            }
        }
        .opacity(slim ? 0 : 1)
        .animation(labelFade(appearing: !slim), value: slim)
        .accessibilityHidden(slim)
        .allowsHitTesting(!slim)
        .background { addressSurface }
        .overlay {
            if slim {
                Button { pane.revealChromeFromTap() } label: {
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
            Image(systemName: BrowserShieldIcon.name(for: session))
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(session.blocksContent && !session.blockingPaused ? colors.accent : colors.text.opacity(0.62))
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .browserControlLabel(String(localized: "Content Blocking", comment: "Browser button"))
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
    func browserControlLabel(_ label: String) -> some View {
        accessibilityLabel(label)
            .help(label)
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect(.highlight)
    }

    func browserSideControl(hidden: Bool) -> some View {
        scaleEffect(hidden ? 0.72 : 1)
            .opacity(hidden ? 0 : 1)
            .accessibilityHidden(hidden)
            .allowsHitTesting(!hidden)
    }

    func browserGlass(surface: Color) -> some View {
        background {
            #if os(visionOS)
            Capsule().fill(.regularMaterial)
            #else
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

// The address bar may be hosted outside the pane, e.g. on the device
// while the page is on an external display. Its delegate is the owning pane.
private final class BrowserAddressField: UITextField {
    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        if markedTextRange == nil {
            for input in [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow] {
                let command = UIKeyCommand(input: input, modifierFlags: [], action: #selector(moveSelection(_:)))
                command.wantsPriorityOverSystemBehavior = true
                commands.append(command)
            }
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if let pane = delegate as? BrowserPaneView, pane.model.usesPresenterControls,
           let close = BrowserPaneView.closeKeyCommand(selector: #selector(closeSplit(_:))) {
            commands.append(close)
        }
        #endif
        return commands
    }

    @objc private func moveSelection(_ command: UIKeyCommand) {
        guard markedTextRange == nil, let pane = delegate as? BrowserPaneView else { return }
        pane.model.suggestions.move(down: command.input == UIKeyCommand.inputDownArrow)
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    @objc private func closeSplit(_ sender: Any?) {
        (delegate as? BrowserPaneView)?.closeSplit(sender)
    }

    @available(iOS 26.0, *)
    override func performClose(_ sender: Any?) {
        (delegate as? BrowserPaneView)?.performClose(sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        if #available(iOS 26.0, *), command.action == #selector(performClose(_:)) {
            command.repeatBehavior = .nonRepeatable
        }
    }
    #endif
}

/// Keep one native responder for the lifetime of the bar. UIKit owns the
/// selection, marked text and clear button throughout an edit.
private struct BrowserAddressEditor: UIViewRepresentable {
    let pane: BrowserPaneView
    let model: BrowserPageModel
    @Environment(\.browserChromeColors) private var colors

    func makeUIView(context: Context) -> UITextField {
        let field = BrowserAddressField()
        field.accessibilityLabel = String(localized: "Address", comment: "Browser address field placeholder")
        field.font = .systemFont(ofSize: 17)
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
        let tint = UIColor(colors.accent)
        let text = UIColor(colors.text)
        if field.tintColor != tint { field.tintColor = tint }
        if field.textColor != text || field.placeholder == nil {
            field.textColor = text
            let placeholder = String(localized: "Search or enter address", comment: "Browser address field placeholder")
            if model.chromeAtBottom {
                field.placeholder = placeholder
            } else {
                field.attributedPlaceholder = NSAttributedString(string: placeholder,
                    attributes: [.foregroundColor: text.withAlphaComponent(0.62)])
            }
        }
        // Observe the model even while focused so cancellation and same-URL
        // submissions refresh the host without needing another WebKit event.
        guard !model.isEditingAddress, !field.isFirstResponder else { return }
        field.textAlignment = .center
        if field.text != model.addressText { field.text = model.addressText }
    }

    // Keep the lock next to the host. The surrounding tap target and the
    // active editor still span the entire space between route and reload.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        guard !model.isEditingAddress, let width = proposal.width else { return nil }
        // UITextField's intrinsic width includes its placeholder, even
        // when a shorter hostname is showing.
        guard let font = uiView.font, let text = uiView.text, !text.isEmpty else { return nil }
        let hostWidth = (text as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: min(width, ceil(hostWidth) + 2), height: uiView.intrinsicContentSize.height)
    }
}

/// An icon button sized for touch in the bar.
struct BrowserChromeButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    var enabled = true
    let action: () -> Void
    @Environment(\.browserChromeColors) private var colors

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? colors.text : colors.text.opacity(0.3))
        .disabled(!enabled)
        .browserControlLabel(label)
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

/// Rapid-click menus on the iPhone can abort inside UIKit while attaching
/// the menu's keyboard layout guide. Use a regular sheet for both ways of
/// opening the page actions, including the Duo toolbar.
private struct BrowserPageMenu<Label: View>: View {
    let pane: BrowserPaneView
    let layout: BrowserBarLayout
    var offersWideView = false
    @ViewBuilder let label: () -> Label
    @State private var presented = false
    @State private var pending: (() -> Void)?

    var body: some View {
        if #available(iOS 27.0, *), UIDevice.current.userInterfaceIdiom == .phone {
            Button { presented = true } label: { label() }
                .sheet(isPresented: $presented, onDismiss: runSelection) {
                    NavigationStack {
                        List {
                            BrowserPageMenuItems(pane: pane, model: pane.model, session: pane.session,
                                                 layout: layout, offersWideView: offersWideView) { action in
                                pending = action
                                presented = false
                            }
                            .browserRow()
                        }
                        .browserGlassSheet()
                        .labelStyle(BrowserRowLabelStyle())
                        .navigationTitle(String(localized: "Page Menu", comment: "Browser button"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                PanelBarButton.confirm(title: String(localized: "Done", comment: "Button")) { presented = false }
                            }
                        }
                    }
                    // The Duo rail presents from the window toolbar, outside the
                    // themed bar, so take the tab's theme from the pane itself.
                    .modifier(BrowserSheetTheme())
                    .browserThemed(pane)
                    // Half height keeps the page in view while zooming or toggling.
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
        } else {
            MenuWithIcons {
                BrowserPageMenuItems(pane: pane, model: pane.model, session: pane.session,
                                     layout: layout, offersWideView: offersWideView)
            } label: { label() }
        }
    }

    // A selection may open another sheet, replace the tab or close this pane.
    private func runSelection() {
        let action = pending
        pending = nil
        action?()
    }
}

/// The page menu's items, shared by the bar's menu and the Duo rail's.
struct BrowserPageMenuItems: View {
    let pane: BrowserPaneView
    @Bindable var model: BrowserPageModel
    let session: BrowserSession
    let layout: BrowserBarLayout
    var offersWideView = false
    var select: ((@escaping () -> Void) -> Void)?
    @State private var history = BrowserHistory.shared

    var body: some View {
        if UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs {
            Section {
                actionButton {
                    if let text = UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string {
                        pane.submitAddress(text)
                    }
                } label: { Label(String(localized: "Paste and Go", comment: "Browser menu"), systemImage: "doc.on.clipboard") }
            }
        }
        Section {
            actionButton { postNewPage(.tab) } label: { Label(String(localized: "New Browser Tab", comment: "Browser menu"), systemImage: "plus.square.on.square") }
            actionButton { postNewPage(.privateTab) } label: { Label(String(localized: "New Private Tab", comment: "Browser menu"), systemImage: "eye.slash") }
            if let url = model.url, LocalFloatingPanes.tab(of: pane) != nil {
                actionButton { pane.open(url, placement: .split(.right)) } label: { Label(String(localized: "Open in Split", comment: "Browser menu"), systemImage: "rectangle.split.2x1") }
                actionButton { pane.open(url, placement: .floating) } label: { Label(String(localized: "Open in Floating Pane", comment: "Browser menu"), systemImage: "macwindow.badge.plus") }
            }
        }
        if !layout.showsForwardAndShield || offersWideView {
            Section {
                if offersWideView {
                    BrowserWideViewButton(pane: pane, select: select)
                }
                if !layout.showsForwardAndShield {
                    actionButton { pane.goForward() } label: { Label(String(localized: "Forward", comment: "Browser button"), systemImage: "chevron.forward") }
                        .disabled(!model.canGoForward)
                    if model.isLoading {
                        actionButton { pane.stopLoading() } label: { Label(String(localized: "Stop", comment: "Browser button"), systemImage: "xmark") }
                    } else {
                        actionButton { pane.reload() } label: { Label(String(localized: "Reload", comment: "Browser button"), systemImage: "arrow.clockwise") }
                    }
                }
                if !layout.showsRouteAndReload {
                    actionButton { model.showsRoute = true } label: {
                        valueLabel(String(localized: "Route", comment: "Browser route popover title"),
                                   value: session.routeLabel,
                                   menuTitle: String(localized: "Route: \(session.routeLabel)", comment: "Browser route chip accessibility label"),
                                   systemImage: session.route.iconName)
                    }
                }
                actionButton { model.showsShield = true } label: {
                    Label(String(localized: "Content Blocking", comment: "Browser button"),
                          systemImage: BrowserShieldIcon.name(for: session))
                }
            }
        }
        Section {
            actionButton { pane.presentFind() } label: { Label(String(localized: "Find on Page", comment: "Browser menu"), systemImage: "magnifyingglass") }
            if select != nil {
                // Each step applies live; the sheet stays up for the next one.
                BrowserZoomRow(pane: pane, model: model)
            } else {
                Menu {
                    Button { pane.stepZoom(1) } label: { Label(String(localized: "Zoom In", comment: "Browser menu"), systemImage: "plus.magnifyingglass") }
                    Button { pane.stepZoom(-1) } label: { Label(String(localized: "Zoom Out", comment: "Browser menu"), systemImage: "minus.magnifyingglass") }
                    Button { pane.setZoom(1) } label: { Label(String(localized: "Actual Size", comment: "Browser menu"), systemImage: "1.magnifyingglass") }
                } label: {
                    Label(String(localized: "Zoom (\(Int((model.pageZoom * 100).rounded()))%)", comment: "Browser menu"), systemImage: "textformat.size")
                }
            }
            Toggle(isOn: Binding(get: { session.requestsDesktopSite }, set: { session.requestsDesktopSite = $0; pane.applySessionSettings() })) {
                Label(String(localized: "Request Desktop Site", comment: "Browser menu"), systemImage: "display")
            }
            if let select {
                NavigationLink {
                    BrowserUserAgentChoices(session: session, selection: userAgentSelection) { select(editCustomAgent) }
                } label: {
                    valueLabel(String(localized: "User Agent", comment: "Browser setting"),
                               value: session.userAgent.displayName, menuTitle: "", systemImage: "person.text.rectangle")
                }
            } else {
                Menu {
                    Picker(selection: userAgentSelection) {
                        BrowserUserAgentOptions(session: session)
                    } label: { EmptyView() }
                    .pickerStyle(.inline)
                    Button(action: editCustomAgent) { Label(String(localized: "Custom…", comment: "Browser menu"), systemImage: "pencil") }
                } label: {
                    Label(String(localized: "User Agent: \(session.userAgent.displayName)", comment: "Browser menu"), systemImage: "person.text.rectangle")
                }
            }
            Toggle(isOn: Binding(get: { session.javaScriptEnabled }, set: { session.javaScriptEnabled = $0; pane.applySessionSettings() })) {
                Label(String(localized: "JavaScript", comment: "Browser menu"), systemImage: "curlybraces")
            }
        }
        if let url = model.url {
            Section {
                actionButton {
                    history.toggleBookmark(url: url, title: model.title)
                } label: {
                    Label(history.isBookmarked(url) ? String(localized: "Remove Bookmark", comment: "Browser menu") : String(localized: "Add Bookmark", comment: "Browser menu"),
                          systemImage: history.isBookmarked(url) ? "bookmark.slash" : "bookmark")
                }
                actionButton { pane.share(url) } label: { Label(String(localized: "Share…", comment: "Browser menu"), systemImage: "square.and.arrow.up") }
                actionButton { UIPasteboard.general.url = url } label: { Label(String(localized: "Copy Link", comment: "Browser menu"), systemImage: "link") }
                actionButton { UIApplication.shared.open(url) } label: { Label(String(localized: "Open in Default Browser", comment: "Browser menu"), systemImage: "safari") }
            }
        }
        Section {
            actionButton { model.sheet = .library } label: { Label(String(localized: "Bookmarks & History", comment: "Browser menu"), systemImage: "book") }
            if !model.downloads.isEmpty {
                actionButton { model.sheet = .downloads } label: { Label(String(localized: "Downloads", comment: "Browser menu"), systemImage: "arrow.down.circle") }
            }
            actionButton { model.sheet = .log } label: { Label(String(localized: "Connection Log", comment: "Browser menu"), systemImage: "list.bullet.rectangle") }
            if session.profileID != nil {
                actionButton { session.saveToProfile() } label: { Label(String(localized: "Save Settings to Profile", comment: "Browser menu"), systemImage: "square.and.arrow.down") }
            }
            actionButton(role: .destructive) {
                model.showsClearDataConfirm = true
            } label: { Label(String(localized: "Clear Website Data…", comment: "Browser menu"), systemImage: "trash") }
        }
        if let (controller, tab) = pane.paneFloatingContext, let action = controller.floatAction(for: pane, in: tab) {
            Section {
                actionButton { pane.menuFloatPane(nil) } label: {
                    Label(action == .float
                          ? String(localized: "Float Pane", comment: "Floating panes: float a pane over the layout")
                          : String(localized: "Dock Pane", comment: "Floating panes: put a floating pane back into the layout"),
                          systemImage: "rectangle.on.rectangle")
                }
            }
        }
        Section {
            actionButton { pane.closePage() } label: {
                Label(String(localized: "Close Page", comment: "Browser menu: close this browser pane"), systemImage: "xmark")
            }
        }
    }

    @ViewBuilder
    private func actionButton<Content: View>(role: ButtonRole? = nil, action: @escaping () -> Void,
                                             @ViewBuilder label: () -> Content) -> some View {
        let button = Button(role: role) {
            if let select { select(action) } else { action() }
        } label: { label() }
        if select != nil, role != nil {
            button.labelStyle(BrowserRowLabelStyle(role: role))
        } else {
            button
        }
    }

    /// The sheet shows the current value trailing, as Settings does; the menu inlines it.
    @ViewBuilder
    private func valueLabel(_ title: String, value: String, menuTitle: String, systemImage: String) -> some View {
        if select != nil {
            LabeledContent {
                Text(value).foregroundStyle(Color.secondary)
            } label: {
                Label(title, systemImage: systemImage)
            }
        } else {
            Label(menuTitle, systemImage: systemImage)
        }
    }

    private var userAgentSelection: Binding<String> {
        Binding(get: { session.userAgent.storageValue }, set: { value in
            session.userAgent = BrowserUserAgent(storageValue: value)
            pane.applySessionSettings()
        })
    }

    private func editCustomAgent() {
        if case .custom(let value) = session.userAgent { model.customAgentText = value }
        model.showsCustomAgent = true
    }

    private func postNewPage(_ kind: BrowserPageRequest.Kind) {
        NotificationCenter.default.post(name: .newBrowserPage, object: pane,
                                        userInfo: [BrowserPageRequest.userInfoKey: BrowserPageRequest(kind: kind)])
    }
}

private struct BrowserWideViewButton: View {
    let pane: BrowserPaneView
    var select: ((@escaping () -> Void) -> Void)?

    var body: some View {
        DuoWideViewButton(isWide: pane.wideViewEnabled) {
            let toggle = { pane.wideViewEnabled.toggle() }
            if let select { select(toggle) } else { toggle() }
        }
        .disabled(pane.model.url?.host() == nil)
    }
}

/// The page sheet's zoom: step out, reset and step in without leaving the sheet.
private struct BrowserZoomRow: View {
    let pane: BrowserPaneView
    let model: BrowserPageModel

    var body: some View {
        HStack {
            Label(String(localized: "Zoom", comment: "Browser menu: page zoom row"), systemImage: "textformat.size")
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Button { pane.stepZoom(-1) } label: { Image(systemName: "minus").frame(height: 20) }
                    .accessibilityLabel(String(localized: "Zoom Out", comment: "Browser menu"))
                Button { pane.setZoom(1) } label: {
                    Text(model.pageZoom, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(minWidth: 44, minHeight: 20)
                }
                .accessibilityLabel(String(localized: "Actual Size", comment: "Browser menu"))
                .accessibilityValue(Text(model.pageZoom, format: .percent.precision(.fractionLength(0))))
                Button { pane.stepZoom(1) } label: { Image(systemName: "plus").frame(height: 20) }
                    .accessibilityLabel(String(localized: "Zoom In", comment: "Browser menu"))
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
    }
}

private struct BrowserUserAgentOptions: View {
    let session: BrowserSession

    var body: some View {
        ForEach(BrowserUserAgent.presets) { preset in
            Text(preset.displayName).tag(preset.storageValue)
        }
        if case .custom = session.userAgent {
            Text(session.userAgent.displayName).tag(session.userAgent.storageValue)
        }
    }
}

/// The page sheet's user agent list, pushed from its row.
private struct BrowserUserAgentChoices: View {
    let session: BrowserSession
    let selection: Binding<String>
    let onCustom: () -> Void

    var body: some View {
        List {
            Picker(selection: selection) {
                BrowserUserAgentOptions(session: session)
            } label: { EmptyView() }
            .pickerStyle(.inline)
            .browserRow()
            Section {
                Button(action: onCustom) {
                    Label(String(localized: "Custom…", comment: "Browser menu"), systemImage: "pencil")
                }
                .browserRow()
            }
        }
        .browserGlassSheet()
        .labelStyle(BrowserRowLabelStyle())
        .navigationTitle(String(localized: "User Agent", comment: "Browser setting"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if !targetEnvironment(macCatalyst) && !os(visionOS)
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
        // The unscaled address bar carries route and shield while presenting.
        // Leave room for the page button instead of a system overflow menu.
        if !model.usesPresenterControls {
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
        }
        ToolbarItem(placement: .topBarTrailing) {
            BrowserPageMenu(pane: pane, layout: .regular, offersWideView: offersWideView) {
                Label(String(localized: "Page Menu", comment: "Browser button"), systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
        }
        .visibilityPriority(model.usesPresenterControls ? .high : .automatic)
    }
}
#endif
