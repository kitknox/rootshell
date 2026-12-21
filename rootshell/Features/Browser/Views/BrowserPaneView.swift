//
//  BrowserPaneView.swift
//  rootshell
//
//  A web page as a split-tree pane: tiled beside terminals, floating or
//  minimized. The WKWebView is a direct subview so it can hold the keyboard;
//  the SwiftUI chrome sits above it. Pages load only after the session's
//  proxy is up, so nothing leaves outside the chosen route.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Combine
import SwiftUI
import UIKit
import WebKit

/// What the chrome and overlays show for one pane.
@MainActor
@Observable
final class BrowserPageModel {
    enum Overlay: Equatable {
        case start
        case error(title: String, message: String)
        case certificate(host: String, port: Int, summary: String)
        case suggestions
    }

    var url: URL?
    var title = ""
    var isLoading = false
    var progress: Double = 0
    var canGoBack = false
    var canGoForward = false
    var isSecure = false
    var address = BrowserAddressBar()
    var suggestions = BrowserSuggestionSelection()
    var addressText: String { address.text(for: url) }
    var isEditingAddress: Bool { address.isEditing }
    /// Keep the underlying page (including certificate and error prompts)
    /// up to date while suggestions cover it.
    var visibleOverlay: Overlay? { isEditingAddress && !usesPresenterControls ? .suggestions : overlay }
    var overlay: Overlay?
    var pageZoom: Double = 1
    var downloads: [BrowserDownloadItem] = []

    enum Sheet: String, Identifiable {
        case log, library, downloads
        var id: String { rawValue }
    }

    var sheet: Sheet?
    var showsRoute = false
    var showsShield = false
    var showsCustomAgent = false
    var customAgentText = ""
    var showsClearDataConfirm = false
    /// A Duo side rail carries the bar's buttons.
    var controlsInRail = false
    var usesPresenterControls = false
    let externalPreview = ExternalPreviewState()
    /// Only iPhone places the address within thumb reach at the bottom.
    var chromeAtBottom = false
    var chromeCollapsed = false
    /// This tab's route, mirrored for views that follow it.
    var route: BrowserRoute = .automatic
}

struct BrowserDownloadItem: Identifiable, Equatable {
    enum State: Equatable { case running, finished, failed(String) }
    let id = UUID()
    let filename: String
    var fileURL: URL?
    var state: State
}

/// A new browser page asked for by a keybind or menu.
struct BrowserPageRequest {
    enum Kind { case tab, privateTab, floating }
    static let userInfoKey = "browserPageRequest"
    let kind: Kind

    init(kind: Kind) { self.kind = kind }

    init(action: KeybindAction) {
        switch action {
        case .new_private_browser: kind = .privateTab
        case .new_floating_browser: kind = .floating
        default: kind = .tab
        }
    }
}

extension Notification.Name {
    /// Asks the opener's window to place a page. Object: the opener pane;
    /// userInfo: `BrowserPlacementRequest.userInfoKey`.
    static let browserPaneRequestsPlacement = Notification.Name("com.rootshell.browserPaneRequestsPlacement")
    /// A keybind or menu wants a new browser page; userInfo may carry a `BrowserPageRequest`.
    static let newBrowserPage = Notification.Name("com.rootshell.newBrowserPage")
}

/// A page the opener wants placed: an already built pane (a popup WebKit is
/// waiting on) or a config to build one from.
struct BrowserPlacementRequest {
    static let userInfoKey = "browserPlacement"
    var pane: BrowserPaneView?
    var config: BrowserSessionConfig
    var placement: BrowserPlacement
}

final class BrowserPaneView: SplitPaneView, ConnectionPane {
    static let barHeight: CGFloat = 60
    static let slimBarHeight: CGFloat = 32
    private var barScroll = BrowserBarScroll()
    private var railInsets: UIEdgeInsets = .zero
    private var appliedRailPercent: UIEdgeInsets = .zero
    private var hasUsedWideView = false
    private weak var addressField: UITextField?
    private var inlineCompletion = BrowserInlineCompletion()
    private var hasNavigated = false
    /// WebKit can restore the previous page's URL after a provisional failure.
    private var pendingGET: URL?
    private var pendingLoad: Task<Void, Never>?
    /// An agent set during a policy decision reaches the outgoing web process;
    /// a page restored from another one keeps the old agent until it's resent.
    private var resendsUserAgentOnCommit = false

    private(set) var config: BrowserSessionConfig
    /// This tab's jar and route; a route change moves the tab to another session.
    private(set) var session: BrowserSession
    let model = BrowserPageModel()
    var windowId: String
    var sourceProfileID: UUID? { config.profileID }
    var userOverrideTitle: String? {
        didSet { refreshTitle() }
    }

    private(set) var webView: WKWebView?
    private var popupConfiguration: WKWebViewConfiguration?
    private var chromeHost: UIHostingController<BrowserChromeView>?
    private var overlayHost: UIHostingController<BrowserOverlayView>?
    // The external display mirrors the controls separately from the web page.
    var chromeView: UIView? { model.usesPresenterControls ? nil : chromeHost?.viewIfLoaded }
    var overlayView: UIView? { overlayHost?.viewIfLoaded }
    weak var previewOverview: CALayer?
    weak var dragPreview: CALayer?

    private let titleSubject = CurrentValueSubject<String, Never>("")
    private var observations: [NSKeyValueObservation] = []
    private var isClosed = false
    private var isOccluded = false
    private var overlayOwnsKeyboard = false
    private var stateSaveTask: Task<Void, Never>?
    private var faviconSubscription: AnyCancellable?
    private var faviconTask: Task<Void, Never>?
    private var pendingTrust: (trust: SecTrust, host: String, port: Int)?
    private var certificatePrompt: BrowserCertificatePrompt?
    /// Answers the page dialog on screen with its fallback.
    private var cancelDialog: (() -> Void)?
    private var backgroundObserver: NSObjectProtocol?
    /// Downloads in flight and where each is saved.
    private var downloadFiles: [ObjectIdentifier: URL] = [:]
    private let openedAt = Date()

    init(config: BrowserSessionConfig, windowId: String, uuid: UUID = UUID(),
         popupConfiguration: WKWebViewConfiguration? = nil) {
        self.config = config
        self.windowId = windowId
        self.popupConfiguration = popupConfiguration
        self.session = BrowserSessions.session(for: config)
        super.init(uuid: uuid, frame: .zero)
        BrowserSessions.retain(session)
        backgroundColor = .systemBackground
        clipsToBounds = true
        model.pageZoom = config.pageZoom ?? 1
        model.route = config.route
        model.url = config.url
        model.title = config.title ?? ""
        observeFavicon()
        refreshTitle()
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveStateNow() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - ConnectionPane

    var paneDisplayName: String { config.displayName }

    var connectionConfig: ConnectionConfig {
        var current = config
        current.url = webView?.url ?? model.url ?? config.url
        current.title = model.title.isEmpty ? config.title : model.title
        current.pageZoom = model.pageZoom == 1 ? nil : model.pageZoom
        current.route = session.route
        return .browser(current)
    }

    var persistableConnectionConfig: ConnectionConfig? {
        guard !session.key.isEphemeral, session.route.isPersistable, config.trustedLoopbackPort == nil else { return nil }
        return connectionConfig
    }

    var connectionInfo: ConnectionInfo? {
        let kind: String
        switch session.key {
        case .standard: kind = String(localized: "Browser", comment: "Browser session kind")
        case .profile(let id): kind = ConnectionProfileManager.shared.profile(for: id)?.name ?? String(localized: "Profile", comment: "Browser session kind")
        case .ephemeral: kind = String(localized: "Private", comment: "Browser session kind")
        }
        return .browser(BrowserConnectionInfo(url: webView?.url ?? model.url, routeDescription: session.routeLabel,
                                              sessionDescription: kind, connectedAt: openedAt))
    }

    var displayTitlePublisher: AnyPublisher<String, Never> { titleSubject.eraseToAnyPublisher() }

    /// Restored and background panes may never create a web view. Follow
    /// the session cache independently of navigation and title changes.
    private func observeFavicon() {
        faviconSubscription = nil
        let fallback = BrandMark.symbol(session.key.isEphemeral ? "eye.slash" : "globe")
        guard let origin = BrowserAddressInput.originKey(for: model.url ?? config.url) else {
            presentation.paneMark = fallback
            return
        }
        faviconSubscription = session.favicons.publisher(for: origin).sink { [weak self] data in
            self?.presentation.paneMark = data.map(BrandMark.image) ?? fallback
        }
    }

    private func refreshTitle() {
        let override = userOverrideTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved: String
        if let override, !override.isEmpty {
            resolved = override
        } else if !model.title.isEmpty {
            resolved = model.title
        } else if let host = model.url?.host() {
            resolved = host
        } else {
            resolved = String(localized: "New Page", comment: "Browser pane title before a page loads")
        }
        if presentation.title != resolved { presentation.title = resolved }
        if titleSubject.value != resolved { titleSubject.send(resolved) }
    }

    // MARK: - Lifecycle

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelPrompts() }
        if isLogicallyFocused, !isClosed {
            MenuShortcutState.shared.setPaneShortcutPolicy(window == nil ? .standard : .releaseTerminalOnly, for: self)
        }
        guard window != nil, !isClosed else { return }
        installHostsIfNeeded()
        if !isOccluded { ensureWebView() }
        if isLogicallyFocused, !overlayOwnsKeyboard {
            session.presenter = self
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let atBottom = prefersBottomChrome
        if model.chromeAtBottom != atBottom {
            model.chromeAtBottom = atBottom
            expandChrome()
        }
        // The split host already sizes panes above the keyboard. Apply the
        // remaining home-indicator clearance only once, outside the controls.
        // Resizing the hosting view during collapse would jump its origin
        // before SwiftUI could animate the capsule.
        let height = model.usesPresenterControls ? 0 : Self.barHeight
        let bottomInset = atBottom && !model.usesPresenterControls ? safeAreaInsets.bottom : 0
        let chrome = CGRect(x: 0, y: atBottom ? max(0, bounds.height - height - bottomInset) : 0,
                            width: bounds.width, height: height + bottomInset)
        let content = atBottom
            ? CGRect(x: 0, y: 0, width: bounds.width, height: chrome.minY)
            : CGRect(x: 0, y: chrome.maxY, width: bounds.width, height: max(0, bounds.height - chrome.maxY))
        chromeHost?.view.frame = chrome.inset(by: railInsets)
        overlayHost?.view.frame = content.inset(by: railInsets)
        guard let webView else { return }
        // Keep the page frame fixed while the controls shrink. Let content
        // pass behind the glass, with room to scroll the last row clear.
        webView.frame = bounds
        updateWidePageStyle()
        let covered = model.chromeCollapsed ? Self.slimBarHeight + bottomInset : chrome.height
        let insets = UIEdgeInsets(top: atBottom ? 0 : covered, left: 0, bottom: atBottom ? covered : 0, right: 0)
        let scroll = webView.scrollView
        if scroll.contentInset.top != insets.top || scroll.contentInset.bottom != insets.bottom {
            // Only pin a page at its start. During a drag, keep the same
            // content under the finger as the bar uncovers more of the page.
            let atStart = scroll.contentOffset.y <= -scroll.adjustedContentInset.top
            scroll.contentInset.top = insets.top
            scroll.contentInset.bottom = insets.bottom
            scroll.verticalScrollIndicatorInsets.top = insets.top
            scroll.verticalScrollIndicatorInsets.bottom = insets.bottom
            if !atBottom, atStart, !scroll.isDragging {
                scroll.contentOffset.y = -scroll.adjustedContentInset.top
            }
        }
        if #available(iOS 26.0, visionOS 26.0, *), webView.obscuredContentInsets != insets {
            webView.obscuredContentInsets = insets
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha >= 0.01 else { return nil }
        // Catalyst and iPad trackpads can scroll WebKit without starting a
        // touch drag. Observe the event without taking over its delivery.
        if event?.type == .scroll, !model.chromeAtBottom, model.visibleOverlay == nil,
           point.y >= (model.chromeCollapsed ? Self.slimBarHeight : Self.barHeight),
           let webView, webView.frame.contains(point) {
            barScroll.noteWheel(at: webView.scrollView.contentOffset.y, time: CACurrentMediaTime())
        }
        // The strip vacated by the shrinking controls belongs to the page.
        if model.chromeCollapsed, let webView, let chrome = chromeHost?.view,
           chrome.frame.contains(point) {
            let uncovered = model.chromeAtBottom
                ? point.y < chrome.frame.minY + Self.barHeight - Self.slimBarHeight
                : point.y >= chrome.frame.minY + Self.slimBarHeight
            if uncovered { return webView.hitTest(convert(point, to: webView), with: event) }
        }
        return super.hitTest(point, with: event)
    }

    private var prefersBottomChrome: Bool {
        #if os(visionOS) || targetEnvironment(macCatalyst)
        return false
        #else
        return traitCollection.userInterfaceIdiom == .phone
        #endif
    }

    override func setOcclusion(_ visible: Bool) {
        isOccluded = !visible
        if visible {
            if window != nil { ensureWebView() }
            webView?.setAllMediaPlaybackSuspended(false)
        } else {
            cancelPrompts()
            webView?.setAllMediaPlaybackSuspended(true)
        }
    }

    override func setWindowActive(_ active: Bool) {
        if active && model.address.needsFocus {
            DispatchQueue.main.async { [weak self] in self?.applyAddressFocusIfNeeded() }
        }
    }

    override func retargetWindow(to windowId: String) {
        self.windowId = windowId
    }

    override func prepareForAttachment(to parentViewController: UIViewController?) -> Bool {
        guard chromeHost != nil || overlayHost != nil else { return true }
        guard let parentViewController else { return false }
        for host in [chromeHost as UIViewController?, overlayHost] {
            guard let host, host.parent !== parentViewController else { continue }
            host.willMove(toParent: nil)
            host.removeFromParent()
            parentViewController.addChild(host)
            host.didMove(toParent: parentViewController)
        }
        return true
    }

    override func prepareForClose() {
        guard !isClosed else { return }
        isClosed = true
        cancelPrompts()
        MenuShortcutState.shared.setPaneShortcutPolicy(.standard, for: self)
        pendingLoad?.cancel()
        stateSaveTask?.cancel()
        faviconTask?.cancel()
        faviconSubscription = nil
        BrowserStateStore.remove(for: uuid)
        observations.removeAll()
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        if let webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.removeFromSuperview()
        }
        webView = nil
        for host in [chromeHost as UIViewController?, overlayHost] {
            host?.willMove(toParent: nil)
            host?.view.removeFromSuperview()
            host?.removeFromParent()
        }
        chromeHost = nil
        overlayHost = nil
        BrowserSessions.release(session)
    }

    // MARK: - Hosts

    /// The presenter owns the address field outside the scaled stage. Preserve
    /// the current draft and refocus once the replacement editor is mounted.
    func setPresenterControls(_ enabled: Bool) {
        guard model.usesPresenterControls != enabled else { return }
        let previous = addressField
        addressField = nil
        if model.isEditingAddress { model.address.requestFocus() }
        previous?.resignFirstResponder()
        model.usesPresenterControls = enabled
        chromeHost?.view.isHidden = enabled
        expandChrome()
        updateOverlayVisibility()
        setNeedsLayout()
    }

    private func installHostsIfNeeded() {
        guard chromeHost == nil, let parent = presentingController() else { return }
        let chrome = UIHostingController(rootView: BrowserChromeView(pane: self, model: model, session: session))
        chrome.view.backgroundColor = .clear
        chrome.sizingOptions = []
        chrome.safeAreaRegions = []
        chrome.view.isHidden = model.usesPresenterControls
        parent.addChild(chrome)
        addSubview(chrome.view)
        chrome.didMove(toParent: parent)
        chromeHost = chrome

        let overlay = UIHostingController(rootView: BrowserOverlayView(pane: self, model: model, session: session))
        overlay.view.backgroundColor = .clear
        overlay.sizingOptions = []
        overlay.safeAreaRegions = [.container]
        parent.addChild(overlay)
        addSubview(overlay.view)
        overlay.didMove(toParent: parent)
        overlayHost = overlay
        updateOverlayVisibility()
        setNeedsLayout()
    }

    func updateOverlayVisibility() {
        if model.visibleOverlay != nil { expandChrome() }
        overlayHost?.view.isHidden = model.visibleOverlay == nil
    }

    func setOverlay(_ overlay: BrowserPageModel.Overlay?) {
        model.overlay = overlay
        updateOverlayVisibility()
    }

    func presentingController() -> UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }

    // MARK: - Web view

    @discardableResult
    func ensureWebView(loadsInitialPage: Bool = true) -> WKWebView {
        if let webView { return webView }
        let configuration = popupConfiguration ?? session.makeConfiguration()
        let isPopup = popupConfiguration != nil
        popupConfiguration = nil
        let webView = WKWebView(frame: bounds, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isInspectable = true
        webView.isFindInteractionEnabled = true
        webView.allowsLinkPreview = true
        webView.customUserAgent = session.userAgent.string
        webView.pageZoom = CGFloat(model.pageZoom)
        webView.backgroundColor = .systemBackground
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.delegate = self
        #if !os(visionOS)
        // Scrolling the page puts the keyboard away, as Safari does.
        webView.scrollView.keyboardDismissMode = .interactive
        #endif
        let tap = UITapGestureRecognizer(target: self, action: #selector(pageTapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        webView.addGestureRecognizer(tap)
        insertSubview(webView, at: 0)
        self.webView = webView
        observe(webView)
        updateSwipeNavigation()
        setNeedsLayout()
        if !isPopup, loadsInitialPage { Task { await loadInitialPage() } }
        return webView
    }

    private func observe(_ webView: WKWebView) {
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.urlDidChange(webView.url) }
            },
            webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.model.title = webView.title ?? ""
                    self.refreshTitle()
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.model.isLoading = webView.isLoading }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.model.progress = webView.estimatedProgress }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.model.canGoBack = webView.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.model.canGoForward = webView.canGoForward }
            },
            webView.observe(\.hasOnlySecureContent, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.model.isSecure = webView.hasOnlySecureContent }
            },
        ]
    }

    private func urlDidChange(_ url: URL?) {
        guard let url else { return }
        let previousOrigin = BrowserAddressInput.originKey(for: model.url)
        model.url = url
        if previousOrigin != BrowserAddressInput.originKey(for: url) {
            faviconTask?.cancel()
            faviconTask = nil
            observeFavicon()
        }
        refreshTitle()
    }

    private func routeReady(for webView: WKWebView) async -> Bool {
        let ready = await session.ensureStarted()
        guard !isClosed, !Task.isCancelled, self.webView === webView else { return false }
        if !ready {
            if case .unavailable(let message) = session.status {
                setOverlay(.error(title: String(localized: "The browser could not start its route.", comment: "Browser error"), message: message))
            }
        }
        return ready
    }

    private func loadInitialPage() async {
        guard let webView, await routeReady(for: webView) else { return }
        // A slow route startup must not supersede a submitted address.
        guard !hasNavigated else { return }
        if config.isPersistable, let state = BrowserStateStore.load(for: uuid) {
            webView.interactionState = state
            if webView.url != nil { return }
        }
        if let url = config.url ?? session.homepage {
            load(url)
        } else {
            setOverlay(.start)
            if isLogicallyFocused, !isOccluded, !model.isEditingAddress { requestAddressFocus() }
        }
    }

    func load(_ url: URL) {
        guard !isClosed else { return }
        hasNavigated = true
        pendingGET = url
        let webView = ensureWebView(loadsInitialPage: false)
        pendingLoad?.cancel()
        pendingLoad = Task {
            guard await routeReady(for: webView) else { return }
            setOverlay(nil)
            session.noteLoadStarted()
            webView.load(URLRequest(url: url))
        }
    }

    /// Opens a typed address or searches with the selected engine.
    func submitAddress(_ text: String) {
        let template = SettingsStore.shared.value(Settings.Browser.searchTemplate)
        guard let url = BrowserAddressInput.url(from: text, searchTemplate: template) else {
            if !model.isEditingAddress { requestAddressFocus() }
            return
        }
        navigateFromAddressBar(to: url)
    }

    func navigateFromAddressBar(to url: URL) {
        finishAddressEditing()
        load(url)
        focusWebView()
    }

    /// Whether a lost focus means the user left the field, rather than the
    /// app or window going to the background with it.
    var holdsActiveWindow: Bool {
        window?.isKeyWindow == true && UIApplication.shared.applicationState == .active
    }

    /// WebKit inherits this pane's appearance for prefers-color-scheme.
    func applyAppearance(_ scheme: ColorScheme) {
        let style: UIUserInterfaceStyle = scheme == .dark ? .dark : .light
        if overrideUserInterfaceStyle != style { overrideUserInterfaceStyle = style }
    }

    func attachAddressField(_ field: UITextField) {
        addressField = field
        field.delegate = self
        field.addTarget(self, action: #selector(addressChanged), for: .editingChanged)
        // A new page can request focus before SwiftUI mounts its field.
        DispatchQueue.main.async { [weak self] in
            self?.applyAddressFocusIfNeeded()
        }
    }

    func requestAddressFocus() {
        if addressField?.isFirstResponder == true {
            model.suggestions.clearSelection()
            addressField?.selectAll(nil)
            return
        }
        expandChrome()
        model.address.requestFocus()
        if !isLogicallyFocused {
            NotificationCenter.default.post(name: .focusSplit, object: self)
        }
        applyAddressFocusIfNeeded()
    }

    @discardableResult
    private func applyAddressFocusIfNeeded() -> Bool {
        guard model.address.needsFocus, isLogicallyFocused, !isOccluded, !isClosed,
              !overlayOwnsKeyboard, holdsActiveWindow, !Ghostty.isSecureDrawProhibitedAtomic,
              let field = addressField, field.window != nil else { return false }
        KeyboardTracker.shared.setInputOwnerWindow(window)
        return field.becomeFirstResponder()
    }

    private func finishAddressEditing() {
        guard model.isEditingAddress || model.address.needsFocus else { return }
        inlineCompletion = BrowserInlineCompletion()
        model.suggestions = BrowserSuggestionSelection()
        model.address.endEditing()
        addressField?.resignFirstResponder()
        updateOverlayVisibility()
    }

    func cancelAddressEditing() {
        finishAddressEditing()
        focusWebView()
    }

    func reload(bypassingCache: Bool = false) {
        guard !isClosed else { return }
        guard let webView else {
            // Rex can target an unvisited pane. Its first load also
            // restores saved history, just as when it becomes visible.
            ensureWebView()
            return
        }
        if case .error = model.overlay, let pendingGET {
            load(pendingGET)
            return
        }
        if webView.url == nil, let url = model.url ?? config.url ?? session.homepage {
            load(url)
            return
        }
        pendingLoad?.cancel()
        pendingLoad = Task {
            guard await routeReady(for: webView) else { return }
            setOverlay(nil)
            session.noteLoadStarted()
            if bypassingCache {
                webView.reloadFromOrigin()
            } else {
                webView.reload()
            }
        }
    }

    func stopLoading() {
        cancelPrompts()
        pendingLoad?.cancel()
        pendingGET = nil
        webView?.stopLoading()
    }
    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }

    func go(to item: WKBackForwardListItem) {
        webView?.go(to: item)
    }

    func presentFind() {
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        // The find bar rides on Apple's keyboard; under ours it's covered.
        TextFieldTouchKeyboard.excludeNextField()
        #endif
        webView?.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    /// Closes this page's pane, as a tab's close button would.
    func closePage() {
        NotificationCenter.default.post(name: .closeSplit, object: self,
                                        userInfo: [GhosttyCommandRouting.userInitiatedCloseSplitKey: true])
    }

    func stepZoom(_ direction: Int) {
        let steps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]
        let current = model.pageZoom
        let next: Double
        if direction > 0 {
            next = steps.first { $0 > current + 0.001 } ?? steps.last!
        } else {
            next = steps.last { $0 < current - 0.001 } ?? steps.first!
        }
        setZoom(next)
    }

    func setZoom(_ zoom: Double) {
        model.pageZoom = zoom
        webView?.pageZoom = CGFloat(zoom)
    }

    func applySessionSettings() {
        guard let webView else { return }
        webView.customUserAgent = session.effectiveUserAgent(for: webView.url)
        webView.configuration.defaultWebpagePreferences.allowsContentJavaScript = session.javaScriptEnabled
        webView.reload()
    }

    private func applyUserAgent(for url: URL, to webView: WKWebView) {
        let agent = session.effectiveUserAgent(for: url)
        // The getter reports WebKit's own agent as "".
        guard (webView.customUserAgent ?? "") != (agent ?? "") else { return }
        webView.customUserAgent = agent
        resendsUserAgentOnCommit = true
    }

    private func resendUserAgentIfNeeded(_ webView: WKWebView) {
        guard resendsUserAgentOnCommit else { return }
        resendsUserAgentOnCommit = false
        let agent = webView.customUserAgent.flatMap { $0.isEmpty ? nil : $0 }
        // Setting the same value sends nothing, so step through another one.
        webView.customUserAgent = agent == nil ? " " : nil
        webView.customUserAgent = agent
    }

    private func updateSwipeNavigation() {
        // Alone in its tab the page may swipe back; beside others the app's tab swipe wins.
        let alone = LocalFloatingPanes.tab(of: self).map { $0.splitTree.paneCount <= 1 } ?? true
        webView?.allowsBackForwardNavigationGestures = alone
    }

    // MARK: - Route

    /// Moves this tab to `route`. WebKit sets the proxy per website data
    /// store, so the tab joins that route's session and its page is rebuilt
    /// there with its back and forward history. A simultaneous navigation
    /// starts fresh so the old page never loads on the new route.
    func changeRoute(_ route: BrowserRoute, loading destination: URL? = nil) {
        guard !isClosed else { return }
        guard route != session.route else {
            if let destination { load(destination) }
            return
        }
        pendingLoad?.cancel()
        cancelPrompts()
        // A queued route change can arrive before the first GET commits.
        let nextPage = destination ?? (webView?.url == nil ? pendingGET : nil)
        pendingGET = nil
        expandChrome()
        faviconTask?.cancel()
        faviconTask = nil
        let state = nextPage == nil ? webView?.interactionState : nil
        let url = webView?.url ?? model.url
        if let old = webView {
            observations.removeAll()
            old.stopLoading()
            old.navigationDelegate = nil
            old.uiDelegate = nil
            old.removeFromSuperview()
            webView = nil
        }
        let previous = session
        config.route = route
        config.unrecognizedRoute = nil
        // The forward vouched for loopback on the old route only.
        config.trustedLoopbackPort = nil
        session = BrowserSessions.session(for: config)
        BrowserSessions.retain(session)
        BrowserSessions.release(previous)
        model.route = route
        // The old web view stopped after its observers were detached.
        model.isLoading = false
        model.progress = 0
        if let nextPage {
            model.url = nextPage
            model.title = ""
            model.canGoBack = false
            model.canGoForward = false
            model.isSecure = false
        }
        observeFavicon()
        refreshTitle()
        chromeHost?.rootView = BrowserChromeView(pane: self, model: model, session: session)
        overlayHost?.rootView = BrowserOverlayView(pane: self, model: model, session: session)
        if isLogicallyFocused { session.presenter = self }
        if let nextPage {
            load(nextPage)
            scheduleStateSave()
            return
        }
        let webView = ensureWebView(loadsInitialPage: false)
        pendingLoad = Task {
            guard await routeReady(for: webView) else { return }
            if let state {
                webView.interactionState = state
            } else if let url {
                webView.load(URLRequest(url: url))
            }
        }
        scheduleStateSave()
    }

    // MARK: - Opening pages

    /// Opens `url` in a new pane of this session.
    func open(_ url: URL, placement: BrowserPlacement) {
        var newConfig = config
        newConfig.url = url
        newConfig.title = nil
        newConfig.route = session.route
        newConfig.trustedLoopbackPort = nil
        requestPlacement(BrowserPlacementRequest(pane: nil, config: newConfig, placement: placement))
    }

    private func requestPlacement(_ request: BrowserPlacementRequest) {
        NotificationCenter.default.post(name: .browserPaneRequestsPlacement, object: self,
                                        userInfo: [BrowserPlacementRequest.userInfoKey: request])
    }

    // MARK: - Focus and keyboard

    override var canBecomeFirstResponder: Bool { true }

    @discardableResult
    override func focusDidChange(_ focused: Bool, skipResign: Bool = false) -> Bool {
        if focused {
            session.presenter = self
            MenuShortcutState.shared.setPaneShortcutPolicy(.releaseTerminalOnly, for: self)
            guard !overlayOwnsKeyboard else { return false }
            KeyboardTracker.shared.setInputOwnerWindow(window)
            return focusWebView()
        } else {
            MenuShortcutState.shared.setPaneShortcutPolicy(.standard, for: self)
            if !skipResign {
                webView?.resignFirstResponder()
                addressField?.resignFirstResponder()
                endEditing(true)
            }
            return false
        }
    }

    @discardableResult
    func focusWebView() -> Bool {
        guard window != nil else { return false }
        // The address field is part of this pane; leave it the keyboard, and
        // hand it back if the app or window took it mid-edit.
        if addressField?.isFirstResponder == true { return true }
        if let chrome = chromeHost?.view, Self.containsFirstResponder(chrome) { return true }
        if model.address.needsFocus { return applyAddressFocusIfNeeded() }
        if model.isEditingAddress { return false }
        if let webView, webView.becomeFirstResponder() { return true }
        return becomeFirstResponder()
    }

    private static func containsFirstResponder(_ view: UIView) -> Bool {
        if view.isFirstResponder { return true }
        return view.subviews.contains { containsFirstResponder($0) }
    }

    override func setOverlayOwnsKeyboard(_ owns: Bool) {
        guard overlayOwnsKeyboard != owns else { return }
        overlayOwnsKeyboard = owns
        if owns {
            webView?.resignFirstResponder()
            addressField?.resignFirstResponder()
            endEditing(true)
        } else {
            DispatchQueue.main.async { [weak self] in self?.reclaimKeyboard(attempt: 0) }
        }
    }

    /// A dismissing sheet keeps `presentedViewController` set for a while.
    private func reclaimKeyboard(attempt: Int) {
        guard !overlayOwnsKeyboard, isLogicallyFocused, !isClosed, window != nil else { return }
        if window?.rootViewController?.presentedViewController != nil, attempt < 24 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.reclaimKeyboard(attempt: attempt + 1)
            }
            return
        }
        focusWebView()
    }

    override var keyCommands: [UIKeyCommand]? {
        let manager = KeybindManager.shared
        var commands = [
            manager.keyCommand(for: .browser_focus_address, selector: #selector(handleFocusAddress), wantsPriority: true),
            manager.keyCommand(for: .browser_reload, selector: #selector(handleReload), wantsPriority: true),
            manager.keyCommand(for: .browser_back, selector: #selector(handleBack), wantsPriority: true),
            manager.keyCommand(for: .browser_forward, selector: #selector(handleForward), wantsPriority: true),
        ].compactMap { $0 }
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape))
        commands.append(escape)
        if MenuShortcutState.menuRailOwnsShortcuts {
            if let close = Self.closeKeyCommand(selector: #selector(closeSplit(_:))) {
                commands.append(close)
            }
        } else {
            commands += PaneKeybindDispatcher.appKeyCommands(selector: #selector(handlePaneKeybind(_:)))
        }
        return commands
    }

    /// Shared with the address editor when presenter controls host it outside
    /// the pane. A sequence leader must not close a page on the first key.
    static func closeKeyCommand(selector: Selector) -> UIKeyCommand? {
        let manager = KeybindManager.shared
        guard let trigger = manager.sequence(for: .close_tab)?.first,
              !manager.isSequencePrefix(trigger),
              !MenuShortcutState.shared.isRecordingCapture,
              let close = manager.keyCommand(for: .close_tab, selector: selector, wantsPriority: true)
        else { return nil }
        if #available(iOS 26.0, macCatalyst 26.0, visionOS 26.0, *) {
            close.repeatBehavior = .nonRepeatable
        }
        return close
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    // The system Close command can win over a responder's priority key
    // command. Consume it here before it reaches the window scene.
    @available(iOS 26.0, *)
    override func performClose(_ sender: Any?) {
        // A keyless File > Close still closes the page after a remap. Ignore
        // a stale system key command while UIKit rebuilds the main menu.
        if sender is UIKeyCommand, MenuShortcutState.shared.releasesSystemCloseShortcut { return }
        closeSplit(sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        if #available(iOS 26.0, *), command.action == #selector(performClose(_:)) {
            command.repeatBehavior = .nonRepeatable
        }
    }
    #endif

    // Catalyst's Close menu sends this selector up the responder chain too.
    @objc func closeSplit(_ sender: Any?) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard isLogicallyFocused, !isClosed, !isOccluded, !overlayOwnsKeyboard,
              !MenuShortcutState.shared.isRecordingCapture else { return }
        #endif
        closePage()
    }

    @objc private func handleFocusAddress() { requestAddressFocus() }
    @objc private func handleReload() { reload() }
    @objc private func handleBack() { goBack() }
    @objc private func handleForward() { goForward() }

    @objc private func handleEscape() {
        if model.isEditingAddress { cancelAddressEditing() }
        else if model.isLoading { stopLoading() }
    }

    @objc private func handlePaneKeybind(_ command: UIKeyCommand) {
        guard let raw = command.propertyList as? String, let action = KeybindAction(rawValue: raw) else { return }
        PaneKeybindDispatcher.perform(action, from: self)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if let enabled = canPerformFloatingAction(action) { return enabled }
        return super.canPerformAction(action, withSender: sender)
    }

    // MARK: - State

    private func scheduleStateSave() {
        guard persistableConnectionConfig != nil else { return }
        stateSaveTask?.cancel()
        stateSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveStateNow()
        }
    }

    private func saveStateNow() {
        guard !isClosed, persistableConnectionConfig != nil, let webView else { return }
        BrowserStateStore.save(webView.interactionState, for: uuid)
    }

    // MARK: - Certificates

    func trustPendingCertificate() {
        guard let pending = pendingTrust else { return }
        session.trustCertificate(pending.trust, host: pending.host, port: pending.port)
        pendingTrust = nil
        setOverlay(nil)
        if let url = model.url { load(url) }
    }

    fileprivate func describe(_ trust: SecTrust) -> String {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            return String(localized: "No certificate", comment: "Browser certificate summary")
        }
        let subject = SecCertificateCopySubjectSummary(leaf) as String? ?? "?"
        let issuer = chain.count > 1 ? (SecCertificateCopySubjectSummary(chain[1]) as String? ?? "?") : subject
        let fingerprint = BrowserSession.fingerprint(of: trust) ?? ""
        let grouped = stride(from: 0, to: min(fingerprint.count, 64), by: 2).map { offset -> String in
            let start = fingerprint.index(fingerprint.startIndex, offsetBy: offset)
            return String(fingerprint[start..<fingerprint.index(start, offsetBy: 2)]).uppercased()
        }.joined(separator: ":")
        return String(localized: "Subject: \(subject)\nIssuer: \(issuer)\nSHA-256: \(grouped)", comment: "Browser certificate summary")
    }
}

// MARK: - WKNavigationDelegate

extension BrowserPaneView: WKNavigationDelegate {
    /// Keys held when a link was clicked; iPadOS reports them from 18.4.
    static func modifierFlags(of action: WKNavigationAction) -> UIKeyModifierFlags {
        if #available(iOS 18.4, macCatalyst 18.4, *) { return action.modifierFlags }
        return []
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.allowsContentJavaScript = session.javaScriptEnabled
        guard let url = navigationAction.request.url else { return (.cancel, preferences) }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
        preferences.preferredContentMode = session.prefersDesktopLayout(for: isMainFrame ? url : webView.url) ? .desktop : .mobile
        let scheme = url.scheme?.lowercased() ?? ""
        if !["http", "https", "about", "blob", "data"].contains(scheme) {
            if navigationAction.targetFrame?.isMainFrame != false, UIApplication.shared.canOpenURL(url) {
                await UIApplication.shared.open(url)
            }
            return (.cancel, preferences)
        }
        let flags = Self.modifierFlags(of: navigationAction)
        if navigationAction.navigationType == .linkActivated, flags.contains(.command) {
            open(url, placement: flags.contains(.shift) ? .split(.right) : .backgroundTab)
            return (.cancel, preferences)
        }
        if navigationAction.shouldPerformDownload { return (.download, preferences) }
        if isMainFrame, scheme == "http" || scheme == "https" {
            // Links and history navigations can start while the foreground
            // check is still replacing the session's listener.
            guard await routeReady(for: webView) else { return (.cancel, preferences) }
            pendingGET = navigationAction.request.httpMethod == "GET" ? url : nil
            applyUserAgent(for: url, to: webView)
        }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        cancelPrompts()
        expandChrome()
        setOverlay(nil)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        pendingGET = nil
        resendUserAgentIfNeeded(webView)
        // A restored back/forward entry may retain a stylesheet from a
        // previous visit on the outer screen.
        if hasUsedWideView { updateWidePageStyle(force: true) }
        scheduleStateSave()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url, !session.key.isEphemeral {
            BrowserHistory.shared.record(url: url, title: webView.title ?? "", sessionKey: session.key)
        }
        scheduleStateSave()
        updateSwipeNavigation()
        fetchFaviconIfNeeded(for: webView)
    }

    private func fetchFaviconIfNeeded(for webView: WKWebView) {
        guard let pageURL = webView.url,
              let originKey = BrowserAddressInput.originKey(for: pageURL) else { return }
        faviconTask?.cancel()
        let currentSession = session
        let trustedPort = config.trustedLoopbackPort
        let generation = currentSession.favicons.generation
        faviconTask = Task { @MainActor [weak webView] in
            await currentSession.favicons.restore?.value
            guard !Task.isCancelled, currentSession.favicons.needsFetch(for: originKey, generation: generation) else { return }
            var candidates: [URL] = []
            if let webView,
               let raw = try? await webView.evaluateJavaScript(Self.faviconDiscoveryScript) as? [String] {
                for href in raw {
                    let isData = href.prefix(5).lowercased() == "data:"
                    let limit = isData ? BrowserSession.maxDataURILength : BrowserSession.maxHTTPURLLength
                    guard href.utf8.count <= limit, let url = URL(string: href) else { continue }
                    candidates.append(url)
                }
            }
            if let fallback = URL(string: "\(originKey)/favicon.ico"),
               !candidates.contains(fallback) {
                candidates.append(fallback)
            }
            guard !Task.isCancelled else { return }
            currentSession.fetchFavicon(
                candidates: candidates,
                originKey: originKey,
                trustedLoopbackPort: trustedPort,
                generation: generation
            )
        }
    }

    private static let faviconDiscoveryScript = """
    (() => {
      const links = Array.from(document.querySelectorAll('link[rel]')).filter(el => {
        const rel = (el.getAttribute('rel') || '').toLowerCase().split(/\\s+/);
        return rel.includes('icon') || rel.includes('apple-touch-icon');
      });
      const scored = links.map(el => {
        const href = el.getAttribute('href');
        if (!href) return null;
        if (href.length > \(BrowserSession.maxDataURILength)) return null;
        let url;
        try { url = new URL(href, document.baseURI).href; } catch { return null; }
        const lower = url.slice(0, 6).toLowerCase();
        if (lower.startsWith('data:')) {
          if (url.length > \(BrowserSession.maxDataURILength)) return null;
        } else if (lower.startsWith('http:') || lower.startsWith('https:')) {
          if (url.length > \(BrowserSession.maxHTTPURLLength)) return null;
        } else {
          return null;
        }
        const rel = (el.getAttribute('rel') || '').toLowerCase();
        const type = (el.getAttribute('type') || '').toLowerCase();
        const sizes = (el.getAttribute('sizes') || '').toLowerCase();
        let score = rel.includes('apple-touch-icon') ? 20 : 10;
        if (type.includes('png')) score += 15;
        else if (type.includes('svg')) score -= 20;
        const m = sizes.match(/(\\d+)x\\d+/);
        if (m) {
          const px = parseInt(m[1], 10);
          if (px >= 32 && px <= 192) score += 20;
          else if (px > 192) score += 10;
        }
        return { url, score };
      }).filter(Boolean).sort((a, b) => b.score - a.score);
      const out = [];
      for (const item of scored) {
        if (!out.includes(item.url)) out.push(item.url);
        if (out.length >= 4) break;
      }
      return out;
    })()
    """

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if BrowserProxyProbe.shouldVerify(after: error) {
            session.verifyProxy()
        }
        show(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        show(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard window != nil, !isOccluded else { return }
        webView.reload()
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodClientCertificate:
            guard let request = BrowserCertificateRequest(space, failures: challenge.previousFailureCount),
                  certificatePrompt == nil, self.webView === webView, !isClosed, !isOccluded,
                  window != nil, let presenter = presentingController(),
                  presenter.presentedViewController == nil, !presenter.isBeingDismissed else {
                // Only an explicit "Continue Without Certificate" may
                // establish an anonymous connection for a browser challenge.
                return (.cancelAuthenticationChallenge, nil)
            }
            let prompt = BrowserCertificatePrompt(request, route: session.routeLabel)
            certificatePrompt = prompt
            defer { certificatePrompt = nil }
            let response = await prompt.present(from: presenter, in: self)
            guard self.webView === webView, !isClosed, !isOccluded, window != nil, !Task.isCancelled else {
                return (.cancelAuthenticationChallenge, nil)
            }
            return response
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = space.serverTrust else { return (.performDefaultHandling, nil) }
            if SecTrustEvaluateWithError(trust, nil) { return (.performDefaultHandling, nil) }
            // A ports-pill page: the SSH tunnel already vouches for the host.
            if let port = config.trustedLoopbackPort, space.port == port, BrowserAddressInput.isIPv4Loopback(space.host) {
                return (.useCredential, URLCredential(trust: trust))
            }
            if session.isTrusted(trust, host: space.host, port: space.port) {
                return (.useCredential, URLCredential(trust: trust))
            }
            pendingTrust = (trust, space.host, space.port)
            setOverlay(.certificate(host: space.host, port: space.port, summary: describe(trust)))
            return (.cancelAuthenticationChallenge, nil)
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodDefault:
            if challenge.previousFailureCount == 0, let saved = challenge.proposedCredential, saved.hasPassword {
                return (.useCredential, saved)
            }
            guard let credential = await promptForCredential(space: space, failed: challenge.previousFailureCount > 0) else {
                return (.cancelAuthenticationChallenge, nil)
            }
            return (.useCredential, credential)
        default:
            return (.performDefaultHandling, nil)
        }
    }

    private func show(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }  // frame load interrupted
        if case .certificate = model.overlay { return }
        var message = error.localizedDescription
        let failedHost = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host() ?? webView?.url?.host()
        if let failedHost, let reason = session.recentFailure(host: failedHost) {
            message = reason
        } else if case .unavailable(let reason) = session.status {
            message = reason
        }
        let title: String
        if case .network(let path) = session.route, path.unavailableReason() != nil {
            title = String(localized: "\(path.shortName) is not available. This page is pinned to \(path.shortName) and was not sent another way.",
                           comment: "Browser error when a pinned network is down")
        } else {
            title = String(localized: "The page could not be opened.", comment: "Browser error")
        }
        setOverlay(.error(title: title, message: message))
    }

    private func promptForCredential(space: URLProtectionSpace, failed: Bool) async -> URLCredential? {
        let alert = UIAlertController(
            title: String(localized: "Sign in to \(space.host)", comment: "Browser HTTP authentication title"),
            message: failed ? String(localized: "The user name or password was not accepted.", comment: "Browser HTTP authentication retry")
                            : space.realm,
            preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = String(localized: "User Name", comment: "Browser HTTP authentication field")
            field.textContentType = .username
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addTextField { field in
            field.placeholder = String(localized: "Password", comment: "Browser HTTP authentication field")
            field.textContentType = .password
            field.isSecureTextEntry = true
        }
        return await runDialog(alert, fallback: nil) { reply in [
            UIAlertAction(title: String(localized: "Cancel", comment: "Button"), style: .cancel) { _ in reply(nil) },
            UIAlertAction(title: String(localized: "Sign In", comment: "Button"), style: .default) { [weak alert] _ in
                let user = alert?.textFields?[0].text ?? ""
                let password = alert?.textFields?[1].text ?? ""
                reply(URLCredential(user: user, password: password, persistence: .forSession))
            },
        ] }
    }

    /// Shows a page dialog, or answers `fallback` when UIKit can't present it
    /// (a sheet is up), so WebKit's completion handler always runs.
    private func runDialog<T: Sendable>(_ alert: UIAlertController, fallback: T,
                                        actions: (_ reply: @escaping (T) -> Void) -> [UIAlertAction]) async -> T {
        guard cancelDialog == nil, !isClosed, !isOccluded, window != nil, let presenter = presentingController(),
              presenter.presentedViewController == nil, !presenter.isBeingDismissed else { return fallback }
        let reply = DialogReply(alert, fallback: fallback)
        cancelDialog = { reply.cancel() }
        defer { cancelDialog = nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                reply.continuation = continuation
                actions { reply.resume($0) }.forEach(alert.addAction)
                presenter.present(alert, animated: true)
                if alert.presentingViewController == nil { reply.cancel() }
            }
        } onCancel: {
            Task { @MainActor in reply.cancel() }
        }
    }

    /// Answers any prompt on screen with its cancel result.
    private func cancelPrompts() {
        certificatePrompt?.cancel()
        cancelDialog?()
    }
}

/// One page dialog. A button, a refused presentation, or the pane's teardown
/// can answer it; only the first wins.
private final class DialogReply<T: Sendable> {
    var continuation: CheckedContinuation<T, Never>?
    private weak var alert: UIAlertController?
    private let fallback: T

    init(_ alert: UIAlertController, fallback: T) {
        self.alert = alert
        self.fallback = fallback
    }

    func resume(_ value: T) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: value)
    }

    func cancel() {
        guard continuation != nil else { return }
        if let alert, alert.presentingViewController != nil, !alert.isBeingDismissed {
            alert.dismiss(animated: true)
        }
        resume(fallback)
    }
}

// MARK: - WKUIDelegate

extension BrowserPaneView: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        var childConfig = config
        childConfig.url = navigationAction.request.url
        childConfig.title = nil
        childConfig.route = session.route
        childConfig.trustedLoopbackPort = nil
        let child = BrowserPaneView(config: childConfig, windowId: windowId, popupConfiguration: configuration)
        let childWebView = child.ensureWebView()
        let sized = windowFeatures.width != nil || windowFeatures.height != nil
        let placement: BrowserPlacement = Self.modifierFlags(of: navigationAction).contains(.command)
            ? .backgroundTab : (sized ? .split(.right) : .tab)
        requestPlacement(BrowserPlacementRequest(pane: child, config: childConfig, placement: placement))
        return childWebView
    }

    func webViewDidClose(_ webView: WKWebView) {
        NotificationCenter.default.post(name: .closeSplit, object: self)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        let alert = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
        await runDialog(alert, fallback: ()) { reply in [
            UIAlertAction(title: String(localized: "OK", comment: "Button"), style: .default) { _ in reply(()) },
        ] }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
        return await runDialog(alert, fallback: false) { reply in [
            UIAlertAction(title: String(localized: "Cancel", comment: "Button"), style: .cancel) { _ in reply(false) },
            UIAlertAction(title: String(localized: "OK", comment: "Button"), style: .default) { _ in reply(true) },
        ] }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let alert = UIAlertController(title: frame.securityOrigin.host, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        return await runDialog(alert, fallback: nil) { reply in [
            UIAlertAction(title: String(localized: "Cancel", comment: "Button"), style: .cancel) { _ in reply(nil) },
            UIAlertAction(title: String(localized: "OK", comment: "Button"), style: .default) { [weak alert] _ in
                reply(alert?.textFields?.first?.text ?? "")
            },
        ] }
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo) async -> UIContextMenuConfiguration? {
        guard let url = elementInfo.linkURL else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            guard let self else { return UIMenu(children: suggested) }
            let opens = UIMenu(options: .displayInline, children: [
                UIAction(title: String(localized: "Open in New Tab", comment: "Browser link menu"),
                         image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in self?.open(url, placement: .tab) },
                UIAction(title: String(localized: "Open in Split", comment: "Browser link menu"),
                         image: UIImage(systemName: "rectangle.split.2x1")) { [weak self] _ in self?.open(url, placement: .split(.right)) },
                UIAction(title: String(localized: "Open in Floating Pane", comment: "Browser link menu"),
                         image: UIImage(systemName: "macwindow.badge.plus")) { [weak self] _ in self?.open(url, placement: .floating) },
            ])
            let copy = UIAction(title: String(localized: "Copy Link", comment: "Browser link menu"),
                                image: UIImage(systemName: "link")) { _ in UIPasteboard.general.url = url }
            let share = UIAction(title: String(localized: "Share…", comment: "Browser link menu"),
                                 image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.share(url) }
            return UIMenu.contextMenuWithImages(children: [opens, copy, share])
        }
    }

    func share(_ url: URL) {
        guard let presenter = presentingController() else { return }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        let anchor = model.usesPresenterControls ? addressField : chromeView
        let source = anchor ?? self
        controller.popoverPresentationController?.sourceView = source
        controller.popoverPresentationController?.sourceRect = CGRect(
            x: max(0, source.bounds.maxX - 40), y: 0, width: 40, height: min(source.bounds.height, Self.barHeight))
        presenter.present(controller, animated: true)
    }
}

// MARK: - Downloads

extension BrowserPaneView: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let folder = documents.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (suggestedFilename as NSString).deletingPathExtension
        let ext = (suggestedFilename as NSString).pathExtension
        var candidate = folder.appendingPathComponent(suggestedFilename)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)")
            index += 1
        }
        model.downloads.append(BrowserDownloadItem(filename: candidate.lastPathComponent, fileURL: candidate, state: .running))
        downloadFiles[ObjectIdentifier(download)] = candidate
        return candidate
    }

    func downloadDidFinish(_ download: WKDownload) {
        updateDownload(download, state: .finished)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        updateDownload(download, state: .failed(error.localizedDescription))
    }

    private func updateDownload(_ download: WKDownload, state: BrowserDownloadItem.State) {
        guard let url = downloadFiles.removeValue(forKey: ObjectIdentifier(download)),
              let index = model.downloads.firstIndex(where: { $0.fileURL == url }) else { return }
        model.downloads[index].state = state
    }
}


// MARK: - Duo front display

extension BrowserPaneView {
    var wideViewEnabled: Bool {
        get {
            guard let host = model.url?.host()?.lowercased() else { return false }
            let sites = session.key.isEphemeral ? session.privateWideSites : BrowserHistory.shared.wideSites
            return sites.contains(host)
        }
        set {
            guard let host = model.url?.host()?.lowercased() else { return }
            if session.key.isEphemeral {
                if newValue { session.privateWideSites.insert(host) } else { session.privateWideSites.remove(host) }
            } else {
                if newValue { BrowserHistory.shared.wideSites.insert(host) } else { BrowserHistory.shared.wideSites.remove(host) }
            }
        }
    }

    func setRailInsets(_ insets: UIEdgeInsets) {
        guard railInsets != insets else { return }
        // A fold or width change rebuilds the system rail at full opacity.
        // Reveal the address controls with it until the next downward drag.
        expandChrome()
        railInsets = insets
        if insets != .zero { hasUsedWideView = true }
        setNeedsLayout()
    }

    /// Let backgrounds and media fill the display. Keep prose and common
    /// controls within the readable column, on whichever side the rail lies.
    /// Use a private content world and remove only our own stylesheet.
    private func updateWidePageStyle(force: Bool = false) {
        // During a fold the window can still report the inner display's
        // width when the outer rail arrives. Track the laid-out page instead.
        guard hasUsedWideView, let webView, webView.bounds.width > 0 else { return }
        let width = webView.bounds.width
        let percent = UIEdgeInsets(top: 0, left: railInsets.left / width * 100,
                                   bottom: 0, right: railInsets.right / width * 100)
        guard force || percent != appliedRailPercent else { return }
        appliedRailPercent = percent
        webView.callAsyncJavaScript("""
            globalThis.rootshellRailStyle?.remove();
            delete globalThis.rootshellRailStyle;
            if ((!left && !right) || !document.documentElement) return;
            const style = document.createElement('style');
            const padding = (left ? 'padding-left:' + left + 'vw !important;' : '') +
                            (right ? 'padding-right:' + right + 'vw !important;' : '');
            style.textContent = `
                :where(p, h1, h2, h3, h4, h5, h6, figcaption, pre, li, nav, form, body > a):not(:where(nav, form, li) *) {
                    box-sizing: border-box; ${padding}
                }
                :where(img, video, canvas) { max-width: 100%; }
                pre { overflow-x: auto; }
            `;
            (document.head || document.documentElement).appendChild(style);
            globalThis.rootshellRailStyle = style;
            """, arguments: ["left": percent.left, "right": percent.right], in: nil, in: .defaultClient,
            completionHandler: nil)
    }
}

// MARK: - Scrolling browser controls

extension BrowserPaneView: UIScrollViewDelegate {
    func revealChromeFromTap() {
        barScroll.ignoreCurrentGesture()
        if let scroll = webView?.scrollView, scroll.isDecelerating || scroll.isScrollAnimating {
            scroll.stopScrollingAndZooming()
        }
        setChromeCollapsed(false)
    }

    private func expandChrome() {
        barScroll.reset(at: webView?.scrollView.contentOffset.y ?? 0)
        setChromeCollapsed(false)
    }

    private func setChromeCollapsed(_ collapsed: Bool) {
        guard model.chromeCollapsed != collapsed else { return }
        model.chromeCollapsed = collapsed
        setNeedsLayout()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        barScroll.reset(at: scrollView.contentOffset.y)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === webView?.scrollView, !model.usesPresenterControls else { return }
        let y = scrollView.contentOffset.y
        let top = -scrollView.adjustedContentInset.top
        if y <= top {
            setChromeCollapsed(false)
            return
        }
        // Ignore rubber-banding, zoom, page scripts and layout adjustments.
        let pointerScroll = !model.chromeAtBottom && barScroll.hasRecentWheelInput(at: CACurrentMediaTime())
        guard scrollView.isDragging || pointerScroll,
              !scrollView.isZooming, model.visibleOverlay == nil, model.url?.host() != nil,
              !model.address.needsFocus, !UIAccessibility.isVoiceOverRunning,
              y < scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom else { return }
        setChromeCollapsed(barScroll.collapsed(afterScrollingTo: y, top: top, wasCollapsed: model.chromeCollapsed))
    }
}

// MARK: - Address editing

extension BrowserPaneView: UITextFieldDelegate {
    func textFieldDidBeginEditing(_ textField: UITextField) {
        guard textField === addressField else { return }
        inlineCompletion = BrowserInlineCompletion()
        let resuming = model.isEditingAddress
        model.address.beginEditing(model.url)
        if textField.text != model.addressText { textField.text = model.addressText }
        textField.textAlignment = .natural
        if !resuming {
            textField.selectedTextRange = textField.textRange(from: textField.beginningOfDocument, to: textField.endOfDocument)
        }
        updateOverlayVisibility()
    }

    @objc private func addressChanged(_ textField: UITextField) {
        guard textField === addressField else { return }
        let text = textField.text ?? ""
        inlineCompletion.edited(from: model.address.draft ?? "", to: text)
        model.suggestions.clearSelection()
        model.address.update(text)
    }

    /// Keep filtering by the typed prefix while UIKit selects the suffix.
    /// Return accepts the full text and typing replaces the selection.
    func completeAddress(prefix: String, completion: String, site: URL? = nil) {
        guard model.suggestions.selected == nil, let field = addressField,
              field.isFirstResponder, field.text == prefix, field.markedTextRange == nil,
              let selection = field.selectedTextRange, selection.isEmpty,
              field.compare(selection.end, to: field.endOfDocument) == .orderedSame,
              inlineCompletion.offer(completion, for: prefix, site: site) else { return }
        field.text = completion
        if let start = field.position(from: field.beginningOfDocument, offset: prefix.utf16.count) {
            field.selectedTextRange = field.textRange(from: start, to: field.endOfDocument)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        // Validate before resigning. Invalid input keeps its keyboard and draft.
        if let selected = model.suggestions.selected {
            navigateFromAddressBar(to: selected.url)
        } else if let site = inlineCompletion.destination(for: textField.text) {
            navigateFromAddressBar(to: site)
        } else {
            submitAddress(textField.text ?? "")
        }
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        guard textField === addressField, model.isEditingAddress else { return }
        inlineCompletion = BrowserInlineCompletion()
        model.suggestions = BrowserSuggestionSelection()
        model.address.endEditing(interrupted: !holdsActiveWindow)
        updateOverlayVisibility()
    }
}

// MARK: - Page taps

extension BrowserPaneView: UIGestureRecognizerDelegate {
    /// A tap on the page focuses this pane and ends address editing.
    @objc fileprivate func pageTapped() {
        finishAddressEditing()
        if !isLogicallyFocused {
            NotificationCenter.default.post(name: .focusSplit, object: self)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
