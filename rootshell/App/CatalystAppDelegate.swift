//
//  CatalystAppDelegate.swift
//  rootshell
//
//  Mac Catalyst app delegate for intercepting system keyboard shortcuts
//

import UIKit
import Combine
import os
import ObjectiveC
import UniformTypeIdentifiers

#if targetEnvironment(macCatalyst)

private let logger = Logger(subsystem: "com.rootshell", category: "CatalystAppDelegate")

@MainActor
private final class CatalystContinuityPasteboardBridge {
    static let shared = CatalystContinuityPasteboardBridge()
    private weak var target: Ghostty.TerminalView?
    private var menuIsActive = false
    private var serviceMayBePending = false

    func arm(for target: Ghostty.TerminalView) {
        self.target = target
        menuIsActive = true
        serviceMayBePending = false
    }

    func noteResigned(_ target: Ghostty.TerminalView) {
        guard self.target === target, menuIsActive else { return }
        // Choosing Insert from iPhone/iPad resigns the UIKit terminal while
        // AppKit keeps the context interaction alive awaiting the result.
        serviceMayBePending = true
    }

    func menuDidEnd(for target: Ghostty.TerminalView) {
        guard self.target === target else { return }
        menuIsActive = false
        // A normal cancellation leaves the terminal as first responder and
        // clears immediately. A selected Service needs the target until AppKit
        // performs its later valid-requestor lookup.
        if !serviceMayBePending || !target.isLogicallyFocused {
            disarm(for: target)
        }
    }

    func disarm(for target: Ghostty.TerminalView) {
        guard self.target === target else { return }
        self.target = nil
        menuIsActive = false
        serviceMayBePending = false
    }

    func makeReceiver(sendType: String?, returnType: String?) -> AnyObject? {
        guard sendType == nil,
              let target,
              target.window != nil,
              let returnType else { return nil }
        guard Self.isAttachmentType(returnType) else { return nil }
        return CatalystContinuityPasteboardReceiver(target: target)
    }

    private static func isAttachmentType(_ type: String) -> Bool {
        guard let contentType = UTType(type) else { return false }
        return contentType.conforms(to: .image) || contentType.conforms(to: .pdf)
    }
}

/// One requestor per native Services query. The menu bridge can be disarmed as
/// soon as its menu closes without invalidating the requestor AppKit already
/// retained for a selected Continuity action.
@MainActor
private final class CatalystContinuityPasteboardReceiver: NSObject {
    private weak var target: Ghostty.TerminalView?
    private var hasDelivered = false

    init(target: Ghostty.TerminalView) {
        self.target = target
        super.init()
    }

    @objc(readSelectionFromPasteboard:)
    private func readSelection(from pasteboard: NSObject) -> Bool {
        guard !hasDelivered, let target, target.window != nil else { return false }
        hasDelivered = true
        defer {
            CatalystContinuityPasteboardBridge.shared.disarm(for: target)
            self.target = nil
        }
        guard let types = pasteboard.value(forKey: "types") as? [String] else {
            logger.error("Continuity service returned a pasteboard without types")
            return false
        }

        logger.info("Continuity service pasteboard types: \(types.joined(separator: "|"), privacy: .public)")

        // A document scan can expose both PDF and an image preview. Keep the
        // PDF so all pages survive; otherwise normalize the first readable
        // native image representation to PNG for the UIKit provider.
        if let pdfType = types.first(where: { type in
            UTType(type)?.conforms(to: .pdf) == true
        }), let data = Self.data(from: pasteboard, type: pdfType), !data.isEmpty {
            target.paste(itemProviders: [Self.provider(data: data, type: UTType.pdf.identifier)])
            return true
        }

        for type in types where Self.isImageType(type) {
            guard let data = Self.data(from: pasteboard, type: type),
                  let image = UIImage(data: data),
                  let pngData = image.pngData(),
                  !pngData.isEmpty else { continue }
            target.paste(itemProviders: [Self.provider(data: pngData, type: UTType.png.identifier)])
            return true
        }

        logger.error("Continuity service supplied no readable image or PDF data")
        return false
    }

    private static func isImageType(_ type: String) -> Bool {
        UTType(type)?.conforms(to: .image) == true
    }

    private static func data(from pasteboard: NSObject, type: String) -> Data? {
        let selector = NSSelectorFromString("dataForType:")
        return pasteboard.perform(selector, with: type)?.takeUnretainedValue() as? Data
    }

    private static func provider(data: Data, type: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }
}

// MARK: - UIApplication Menu Actions Extension
// These methods are on UIApplication to ensure they're always in the responder chain.
// On older macOS with SwiftUI's @UIApplicationDelegateAdaptor, the AppDelegate may not
// be properly reachable in the responder chain for menu validation.

extension UIApplication {

    // MARK: File Menu Actions
    // All actions use sendAction to route through responder chain to the focused terminal

    @objc func ghostty_newLocalShell(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuCreateLocalShell(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_newTab(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuNewTab(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_newWindow(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuNewWindow(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_duplicateSshTab(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuDuplicateTabWithSSH(_:)), to: nil, from: sender, for: nil)
    }

    // MARK: Edit Menu Actions

    @objc func ghostty_clearScreen(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuClearScreen(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_find(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.findInTerminal(_:)), to: nil, from: sender, for: nil)
    }

    // MARK: Terminal Menu Actions

    /// Reserved Cmd+Period chord, delivered via the menu rail. The nil-target
    /// walk starts at the first responder, so a recording ShortcutCaptureUIView
    /// wins over the focused terminal's handler.
    @objc func ghostty_systemCancel(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuSystemCancel(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_increaseFontSize(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.increaseFontSize(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_decreaseFontSize(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.decreaseFontSize(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_resetFontSize(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.resetFontSizeToDefault(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_splitRight(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuSplitRight(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_splitDown(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuSplitDown(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_focusSplitLeft(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuNavigateSplitLeft(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_focusSplitRight(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuNavigateSplitRight(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_focusSplitUp(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuNavigateSplitUp(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_focusSplitDown(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuNavigateSplitDown(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleSplitZoom(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleSplitZoom(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_equalizeSplits(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuEqualizeSplits(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_choosePaneToZoom(_ sender: Any?) {
        sendMenuAction(#selector(Ghostty.TerminalView.menuChoosePaneToZoom(_:)), from: sender)
    }

    @objc func ghostty_choosePaneToSwap(_ sender: Any?) {
        sendMenuAction(#selector(Ghostty.TerminalView.menuChoosePaneToSwap(_:)), from: sender)
    }

    @objc func ghostty_toggleTabBar(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleTabBar(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleGroupMode(_ sender: Any?) {
        if !sendAction(#selector(Ghostty.TerminalView.menuToggleGroupMode(_:)), to: nil, from: sender, for: nil) {
            menuToggleGroupMode(sender)
        }
    }

    @objc func ghostty_toggleTabSwitcher(_ sender: Any?) {
        menuToggleTabSwitcher(VNCReservedKeyboardShortcut.toggleTabSwitcher.notificationSender)
    }

    @objc func ghostty_toggleTabExpose(_ sender: Any?) {
        if !sendAction(#selector(Ghostty.TerminalView.menuToggleTabExpose(_:)), to: nil, from: sender, for: nil) {
            menuToggleTabExpose(sender)
        }
    }

    @objc func ghostty_previousGroup(_ sender: Any?) {
        menuPreviousGroup(sender)
    }

    @objc func ghostty_nextGroup(_ sender: Any?) {
        menuNextGroup(sender)
    }

    @objc func ghostty_toggleTransparency(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleTransparency(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleTitleBar(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleTitleBar(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleAutoRedact(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleAutoRedact(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleBackgroundEffect(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleBackgroundEffect(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_scrollPageUp(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuScrollPageUp(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_scrollPageDown(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuScrollPageDown(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_scrollToTop(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuScrollToTop(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_scrollToBottom(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuScrollToBottom(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleThemePicker(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleThemePicker(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleClipboardManager(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleClipboardManager(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleCompose(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleCompose(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleMouseCapture(_ sender: Any?) {
        if !sendAction(NSSelectorFromString("toggleVNCKeyboardCapture:"), to: nil, from: sender, for: nil) {
            sendAction(#selector(Ghostty.TerminalView.menuToggleMouseCapture(_:)), to: nil, from: sender, for: nil)
        }
    }

    @objc func ghostty_toggleFullScreen(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleFullScreen(_:)), to: nil, from: sender, for: nil)
    }

    // MARK: Shell Menu Actions

    @objc func ghostty_browseHosts(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuBrowseHosts(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_browseProfiles(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuBrowseProfiles(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_openSettings(_ sender: Any?) {
        menuOpenSettings(VNCReservedKeyboardShortcut.openSettings.notificationSender)
    }

    @objc func ghostty_toggleAIAgent(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleAIAgent(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleVoiceAgent(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleVoiceAgent(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_toggleDictation(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuToggleDictation(_:)), to: nil, from: sender, for: nil)
    }

    // MARK: Tabs Menu Actions

    @objc func ghostty_previousTab(_ sender: Any?) {
        menuPreviousTab(VNCReservedKeyboardShortcut.previousTab.notificationSender)
    }

    @objc func ghostty_nextTab(_ sender: Any?) {
        menuNextTab(VNCReservedKeyboardShortcut.nextTab.notificationSender)
    }

    @objc func ghostty_showTmuxSessions(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuShowTmuxSessions(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_discoverSessions(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuDiscoverSessions(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_detachSession(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuDetachSession(_:)), to: nil, from: sender, for: nil)
    }

    @objc func ghostty_detachOtherClients(_ sender: Any?) {
        sendAction(#selector(Ghostty.TerminalView.menuDetachOtherClients(_:)), to: nil, from: sender, for: nil)
    }

    // One selector per tab: UIKit refuses to display a menu that repeats an
    // action, so a single ghostty_selectTab: shared by Tab 1-9 silently dropped
    // the whole Tabs menu.
    @objc func ghostty_selectTab1(_ sender: Any?) { ghostty_selectTab(1, sender) }
    @objc func ghostty_selectTab2(_ sender: Any?) { ghostty_selectTab(2, sender) }
    @objc func ghostty_selectTab3(_ sender: Any?) { ghostty_selectTab(3, sender) }
    @objc func ghostty_selectTab4(_ sender: Any?) { ghostty_selectTab(4, sender) }
    @objc func ghostty_selectTab5(_ sender: Any?) { ghostty_selectTab(5, sender) }
    @objc func ghostty_selectTab6(_ sender: Any?) { ghostty_selectTab(6, sender) }
    @objc func ghostty_selectTab7(_ sender: Any?) { ghostty_selectTab(7, sender) }
    @objc func ghostty_selectTab8(_ sender: Any?) { ghostty_selectTab(8, sender) }
    @objc func ghostty_selectTab9(_ sender: Any?) { ghostty_selectTab(9, sender) }

    private func ghostty_selectTab(_ index: Int, _ sender: Any?) {
        let selector: Selector
        switch index {
        case 1: selector = #selector(Ghostty.TerminalView.menuSelectTab1(_:))
        case 2: selector = #selector(Ghostty.TerminalView.menuSelectTab2(_:))
        case 3: selector = #selector(Ghostty.TerminalView.menuSelectTab3(_:))
        case 4: selector = #selector(Ghostty.TerminalView.menuSelectTab4(_:))
        case 5: selector = #selector(Ghostty.TerminalView.menuSelectTab5(_:))
        case 6: selector = #selector(Ghostty.TerminalView.menuSelectTab6(_:))
        case 7: selector = #selector(Ghostty.TerminalView.menuSelectTab7(_:))
        case 8: selector = #selector(Ghostty.TerminalView.menuSelectTab8(_:))
        case 9: selector = #selector(Ghostty.TerminalView.menuSelectTab9(_:))
        default: return
        }
        sendAction(selector, to: nil, from: sender, for: nil)
    }

    // MARK: App Menu Actions (legacy macOS only)
    // These are needed because CatalystAppDelegate isn't reachable in responder chain on older macOS
    // We implement the logic directly here rather than delegating, as the delegate cast can fail

    @objc func ghostty_showAbout(_ sender: Any?) {
        // Build credits as an attributed string
        let credits = NSMutableAttributedString()

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        paragraphStyle.paragraphSpacing = 8

        // Use NSColor for AppKit About panel (UIColor doesn't translate correctly)
        guard let nsColorClass = NSClassFromString("NSColor") as? NSObject.Type,
              let secondaryLabelColor = nsColorClass.value(forKey: "secondaryLabelColor") else {
            return
        }

        let normalAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11),
            .foregroundColor: secondaryLabelColor,
            .paragraphStyle: paragraphStyle
        ]

        let linkAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11),
            .link: URL(string: "https://www.rootshell.com")!,
            .paragraphStyle: paragraphStyle
        ]

        credits.append(NSAttributedString(string: "By Kit Knox\n", attributes: normalAttributes))
        credits.append(NSAttributedString(string: "www.rootshell.com\n\n", attributes: linkAttributes))
        credits.append(NSAttributedString(string: "Terminal emulator based on libghostty\nby Mitchell Hashimoto", attributes: normalAttributes))

        // Use dynamic Objective-C runtime to access NSApplication (not directly available in Catalyst)
        guard let nsAppClass = NSClassFromString("NSApplication") as? NSObject.Type else { return }
        guard let nsApp = nsAppClass.value(forKey: "sharedApplication") as? NSObject else { return }

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
        var options: [String: Any] = [
            "Credits": credits,
            "ApplicationName": "Rootshell",
            "ApplicationVersion": "\(version) (\(BuildInfo.date))"
        ]
        if let applicationIcon = AppIconManager.shared.makeMacCatalystAboutPanelIcon() {
            options["ApplicationIcon"] = applicationIcon
        }

        nsApp.perform(NSSelectorFromString("orderFrontStandardAboutPanelWithOptions:"), with: options)
    }

    @objc func ghostty_close(_ sender: Any?) {
        logger.info("ghostty_close called")
        if SettingsWindowController.shared.closeIfKey() { return }
        let handled = sendAction(
            #selector(Ghostty.TerminalView.closeSplit(_:)),
            to: nil,
            from: sender,
            for: nil
        )
        logger.info("ghostty_close: sendAction returned \(handled)")
    }

    @objc func ghostty_quit(_ sender: Any?) {
        logger.info("ghostty_quit called")

        // Check if there are open tabs
        let hasOpenTabs = SessionTracker.shared.hasOpenTabs
        let tabCount = SessionTracker.shared.totalTabCount

        guard hasOpenTabs else {
            logger.info("No open tabs, quitting immediately")
            ghostty_performQuit()
            return
        }

        logger.info("Open tabs detected (\(tabCount)), showing confirmation")
        ghostty_showQuitConfirmation(tabCount: tabCount)
    }

    private func ghostty_showQuitConfirmation(tabCount: Int) {
        // Find active window scene for presenting alert
        guard let windowScene = connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let rootVC = windowScene.windows.first?.rootViewController else {
            logger.warning("Could not find window to present quit confirmation, quitting anyway")
            ghostty_performQuit()
            return
        }

        let message = tabCount == 1
            ? "You have 1 open terminal. Are you sure you want to quit?"
            : "You have \(tabCount) open terminals. Are you sure you want to quit?"

        let alert = UIAlertController(
            title: "Quit Rootshell?",
            message: message,
            preferredStyle: .alert
        )

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))

        alert.addAction(UIAlertAction(title: "Quit", style: .destructive) { [weak self] _ in
            self?.ghostty_performQuit()
        })

        // Find the topmost presented controller to avoid presentation conflicts
        var presenter = rootVC
        while let presented = presenter.presentedViewController {
            presenter = presented
        }

        presenter.present(alert, animated: true)
    }

    private func ghostty_performQuit() {
        logger.info("Performing quit")

        // Stop helper process first
        HelperConnection.shared.stopHelper()

        // Request destruction of all scene sessions first
        for session in connectedScenes.compactMap({ $0 as? UIWindowScene }).map({ $0.session }) {
            requestSceneSessionDestruction(session, options: nil)
        }

        // Use NSRunningApplication.current.terminate() for clean app termination
        // This properly goes through the app lifecycle unlike NSApplication.terminate
        // which doesn't always work correctly in Mac Catalyst
        guard let nsRunningAppClass = NSClassFromString("NSRunningApplication") as? NSObject.Type,
              let currentApp = nsRunningAppClass.value(forKey: "currentApplication") as? NSObject else {
            logger.error("Could not access NSRunningApplication to quit")
            return
        }

        currentApp.perform(NSSelectorFromString("terminate"))
    }

    // MARK: - Update Actions (Standalone Mac Catalyst only)

    #if STANDALONE
    @objc func ghostty_checkForUpdates(_ sender: Any?) {
        Task { @MainActor in
            let updates = UpdateManager.shared
            // A background check has no Sparkle progress window.
            if updates.shouldPrepareUpdate { SettingsWindowController.shared.show(.softwareUpdates) }
            updates.checkForUpdates()
        }
    }
    #endif
}

class CatalystAppDelegate: AppDelegate {

    // MARK: - CloudKit Sync Debouncing

    /// Last time we auto-synced on app activation (debounce to avoid excessive syncs)
    private var lastActivationSyncDate: Date?
    private let activationSyncInterval: TimeInterval = 180 // 3 minutes

    // MARK: - Menu Shortcuts

    /// Rebuilds the menu bar when keybinds change or shortcut recording starts
    /// or stops, so key equivalents set in buildMenu(with:) stay current.
    private var menuShortcutObserver: AnyCancellable?
    #if STANDALONE
    private var updateMenuObserver: AnyCancellable?
    #endif

    // MARK: - Application Lifecycle

    override func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Call super to register for remote notifications (CloudKit push)
        _ = super.application(application, didFinishLaunchingWithOptions: launchOptions)

        // Load Rootshell.sdef so AppleScript commands dispatch from the
        // first AppleEvent (see Features/Automation/AppleScriptCommands).
        _ = NSScriptSuiteRegistry.shared()

        #if STANDALONE
        let updates = UpdateManager.shared
        updates.start()
        // Coalesce the quick availability changes while Sparkle probes for
        // an existing installation and schedules the next check.
        updateMenuObserver = updates.$status
            .combineLatest(updates.$canCheckForUpdates, updates.$automaticUpdates)
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .map { _ in (updates.actionTitle, updates.canCheckForUpdates) }
            .removeDuplicates { $0 == $1 }
            .sink { _ in UIMenuSystem.main.setNeedsRebuild() }

        // Visor: register the global hotkey if the user has it enabled.
        VisorHotkeyManager.shared.registerIfEnabled()
        #endif

        MouseNavigationButtons.install()

        // Mac Catalyst: Use NSWorkspace notification for app activation (Cmd-Tab)
        // scenePhase and UIApplication.didBecomeActiveNotification don't fire reliably
        setupWorkspaceActivationObserver()
        setupApplicationHideObserver()
        setupMenuShortcutObserver()
        // AppKit owns Continuity Camera's Services handoff even in Catalyst.
        // Install after launch, once the native NSApplication subclass exists.
        DispatchQueue.main.async { [weak self] in
            self?.installContinuityPasteboardInterposer()
        }
        #if STANDALONE
        setupVisorAutohideObserver()
        // Deferred: the UIKit shim installs the NSApplication delegate as
        // part of launch; one runloop turn later it is reliably in place.
        DispatchQueue.main.async { [weak self] in
            self?.installDockReopenInterposer()
        }
        #endif

        // Disable the macOS "press and hold for accent characters" popup.
        // Terminal users need key repeat (e.g., holding h/j/k/l in vim).
        // This only affects this app, not the system-wide setting.
        UserDefaults.standard.set(false, forKey: "ApplePressAndHoldEnabled")

        // Eagerly load saved window state so the restore-phase signal
        // (`hasPendingRegularWindowRestoration`) is authoritative inside
        // `CatalystSceneDelegate.scene(_:willConnectTo:)`, which runs before any
        // MainView.onAppear lazy-load. That gate decides whether a connecting
        // window is pre-sized from its saved frame (launch restore) or sized to
        // the last-focused window via the cascade (a genuine Cmd-N window).
        // Skipped when the device is locked at a cold/background launch — the gate
        // then falls back to false (treated as a new window), which is harmless.
        if ProtectedDataGuard.isAvailable {
            WindowStateManager.shared.ensureStateLoaded()

            // Overlap helper spawn with Ghostty/UI init so the first local shell
            // is not serialized behind MainView.onAppear. Concurrent callers share
            // one in-flight ensure via HelperConnection.
            Task {
                _ = await HelperConnection.shared.ensureHelperRunning()
            }
        }

        return true
    }

    @MainActor
    static func armContinuityPasteboardReceiver(for terminal: Ghostty.TerminalView) {
        CatalystContinuityPasteboardBridge.shared.arm(for: terminal)
    }

    @MainActor
    static func noteContinuityPasteboardTargetResigned(_ terminal: Ghostty.TerminalView) {
        CatalystContinuityPasteboardBridge.shared.noteResigned(terminal)
    }

    @MainActor
    static func continuityPasteboardMenuDidEnd(for terminal: Ghostty.TerminalView) {
        CatalystContinuityPasteboardBridge.shared.menuDidEnd(for: terminal)
    }

    private static var continuityPasteboardInterposerInstalled = false

    /// Override NSApplication's Services requestor lookup for the narrow case
    /// UIKit fails to bridge: a no-input service returning an image or PDF to
    /// the terminal whose context menu is currently open.
    private func installContinuityPasteboardInterposer() {
        guard !Self.continuityPasteboardInterposerInstalled else { return }
        let selector = NSSelectorFromString("validRequestorForSendType:returnType:")
        guard let nsAppClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let sharedApp = nsAppClass.value(forKey: "sharedApplication") as? NSObject,
              let applicationClass = object_getClass(sharedApp),
              let inheritedMethod = class_getInstanceMethod(applicationClass, selector) else {
            logger.warning("Could not install Continuity Services pasteboard receiver")
            return
        }

        let originalIMP = method_getImplementation(inheritedMethod)
        typealias ValidRequestorFunc = @convention(c) (
            NSObject, Selector, NSString?, NSString?
        ) -> AnyObject?

        let block: @convention(block) (
            NSObject, NSString?, NSString?
        ) -> AnyObject? = { application, sendType, returnType in
            if let receiver = MainActor.assumeIsolated({
                CatalystContinuityPasteboardBridge.shared.makeReceiver(
                    sendType: sendType as String?,
                    returnType: returnType as String?
                )
            }) {
                logger.info(
                    "Routing native Services result to terminal (return type: \((returnType as String?) ?? "nil", privacy: .public))"
                )
                return receiver
            }

            return unsafeBitCast(originalIMP, to: ValidRequestorFunc.self)(
                application,
                selector,
                sendType,
                returnType
            )
        }

        let replacement = imp_implementationWithBlock(block)
        // Add an override when the implementation is inherited; replacing the
        // Method returned for an inherited selector would mutate NSResponder
        // globally. If this concrete NSApplication subclass already overrides
        // it, replace only that implementation.
        if !class_addMethod(applicationClass, selector, replacement, "@@:@@"),
           let concreteMethod = class_getInstanceMethod(applicationClass, selector) {
            method_setImplementation(concreteMethod, replacement)
        }
        Self.continuityPasteboardInterposerInstalled = true
        logger.info("Installed Continuity Services pasteboard receiver")
    }

    private func setupApplicationHideObserver() {
        guard let nsApplicationClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let application = nsApplicationClass.value(forKey: "sharedApplication") as? NSObject else {
            logger.warning("Could not access NSApplication for hide notifications")
            return
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidHideViaAppKit),
            name: NSNotification.Name("NSApplicationDidHideNotification"),
            object: application
        )
        logger.info("Registered for NSApplication hide notifications")
    }

    /// MenuShortcutState republishes after every keybind change and whenever
    /// shortcut recording starts or stops — exactly when the key equivalents
    /// in buildMenu(with:) go stale. @Published emits before the value is
    /// stored, so hop a runloop turn before asking for the rebuild.
    private func setupMenuShortcutObserver() {
        menuShortcutObserver = MenuShortcutState.shared.$shortcuts
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in
                UIMenuSystem.main.setNeedsRebuild()
            }
    }

    #if STANDALONE
    /// AppKit consults `applicationShouldHandleReopen:hasVisibleWindows:` on
    /// every Dock-click reopen — the only hook that reliably fires when the
    /// hidden visor's scene session swallows the reopen: after `orderOut:`
    /// the scene stays foregroundActive, so no scene event ever arrives and
    /// UIKit's reopen handling does nothing visible. Catalyst's UIKit shim
    /// owns the NSApplication delegate, so interpose the method there.
    private static var dockReopenInterposerInstalled = false

    private func installDockReopenInterposer() {
        guard !Self.dockReopenInterposerInstalled else { return }
        guard let nsAppClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let sharedApp = nsAppClass.value(forKey: "sharedApplication") as? NSObject,
              let delegate = sharedApp.value(forKey: "delegate") as? NSObject,
              let delegateClass = object_getClass(delegate) else {
            return
        }

        let selector = NSSelectorFromString("applicationShouldHandleReopen:hasVisibleWindows:")
        typealias ReopenFunc = @convention(c) (NSObject, Selector, NSObject, Bool) -> Bool
        let originalIMP: IMP? = class_getInstanceMethod(delegateClass, selector)
            .map { method_getImplementation($0) }

        let block: @convention(block) (NSObject, NSObject, Bool) -> Bool = { target, app, hasVisibleWindows in
            let handled = MainActor.assumeIsolated {
                CatalystAppDelegate.handleDockReopen(hasVisibleWindows: hasVisibleWindows)
            }
            if handled { return false }
            if let originalIMP {
                return unsafeBitCast(originalIMP, to: ReopenFunc.self)(target, selector, app, hasVisibleWindows)
            }
            return true
        }

        let imp = imp_implementationWithBlock(block)
        if let method = class_getInstanceMethod(delegateClass, selector) {
            method_setImplementation(method, imp)
        } else {
            class_addMethod(delegateClass, selector, imp, "B@:@B")
        }
        Self.dockReopenInterposerInstalled = true
    }

    /// Returns true when the reopen was handled here: no visible windows,
    /// only the hidden visor's scene connected, no summon in flight — the
    /// state where the system reopen does nothing. Opens a main window via
    /// the same nil-session activation Cmd-N uses.
    private static func handleDockReopen(hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return false }
        let scenes = UIApplication.shared.connectedScenes
        let hasVisorScene = scenes.contains { CatalystSceneDelegate.isVisorScene($0) }
        let hasRegularScene = scenes.contains {
            $0 is UIWindowScene && !CatalystSceneDelegate.isVisorScene($0)
        }
        guard hasVisorScene, !hasRegularScene,
              !VisorController.shared.isVisible,
              !VisorSceneLifecycle.summonInFlight else { return false }
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil, errorHandler: nil)
        return true
    }

    private func setupVisorAutohideObserver() {
        guard let nsApplicationClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let application = nsApplicationClass.value(forKey: "sharedApplication") as? NSObject else {
            return
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidResignActiveForVisor),
            name: NSNotification.Name("NSApplicationDidResignActiveNotification"),
            object: application
        )
    }

    @objc private func applicationDidResignActiveForVisor(_ notification: Notification) {
        Task { @MainActor in
            guard VisorSettings.shared.autohide,
                  VisorController.shared.isVisible else { return }
            VisorController.shared.hide()
        }
    }
    #endif

    private func setupWorkspaceActivationObserver() {
        // Access NSWorkspace via Objective-C runtime (not directly available in Catalyst)
        guard let nsWorkspaceClass = NSClassFromString("NSWorkspace") as? NSObject.Type,
              let workspace = nsWorkspaceClass.value(forKey: "sharedWorkspace") as? NSObject,
              let notificationCenter = workspace.value(forKey: "notificationCenter") as? NotificationCenter else {
            logger.warning("Could not access NSWorkspace for activation notifications")
            return
        }

        notificationCenter.addObserver(
            self,
            selector: #selector(workspaceDidActivateApp),
            name: NSNotification.Name("NSWorkspaceDidActivateApplicationNotification"),
            object: nil
        )
        logger.info("Registered for NSWorkspace activation notifications")
    }

    @objc private func workspaceDidActivateApp(_ notification: Notification) {
        // Check if this activation is for our app
        guard let app = notification.userInfo?["NSWorkspaceApplicationKey"] as? NSObject,
              let bundleId = app.value(forKey: "bundleIdentifier") as? String,
              bundleId == Bundle.main.bundleIdentifier else {
            return
        }

        // Ahead of the debounce: pushes the extension decrypted while the app
        // was not running must reach the arbitration ledger on every activation.
        Task { @MainActor in PushNotificationRouter.syncDelivered() }

        // Debounce: only sync once every 3 minutes on activation
        if let lastSync = lastActivationSyncDate,
           Date().timeIntervalSince(lastSync) < activationSyncInterval {
            logger.debug("App activated, skipping sync (last sync \(Int(Date().timeIntervalSince(lastSync)))s ago)")
            return
        }

        logger.info("App activated via NSWorkspace, triggering CloudKit sync")
        lastActivationSyncDate = Date()

        Task { @MainActor in
            if CloudKitSyncManager.shared.isSyncEnabled {
                try? await CloudKitSyncManager.shared.syncNow()
            }
        }
    }

    @objc private func applicationDidHideViaAppKit(_ notification: Notification) {
        persistCatalystStateAndWindowGeometry(reason: "hide")
    }

    func applicationWillTerminate(_ application: UIApplication) {
        persistCatalystStateAndWindowGeometry(reason: "terminate")
        ScrollbackPersistenceManager.shared.flushForTermination()

        #if STANDALONE
        // Destroy the visor scene on clean termination so the OS never
        // persists it for restoration — that keeps the common quit path
        // flash-free (the next launch has no zombie to suppress). The
        // willConnectTo backstop only has to cover crash/force-quit, where
        // this never runs. We intentionally do NOT clear
        // VisorSceneLifecycle.persistedSceneId here: if this destroy races the
        // OS's session snapshot and the scene restores anyway, the persisted
        // id is what lets the backstop recognize it reliably (the
        // configuration-name/userActivity heuristics are unreliable at cold
        // launch). The id only ever matches a scene actually being restored
        // under that exact identifier, so leaving it is harmless.
        for scene in application.connectedScenes
        where CatalystSceneDelegate.isVisorScene(scene) {
            application.requestSceneSessionDestruction(scene.session, options: nil)
        }
        #endif

        // Stop the helper process on app termination
        // Child processes on macOS don't auto-terminate when parent exits - they become orphans
        HelperConnection.shared.stopHelper()
    }

    private func persistCatalystStateAndWindowGeometry(reason: String) {
        saveConnectedWindowGeometry()

        guard let state = WindowStateManager.shared.gatherState() else {
            logger.info("Catalyst \(reason): no window state available to persist")
            return
        }

        let didWrite = WindowStateManager.writeStateToDisk(state)
        logger.info("Catalyst \(reason): window state persistence \(didWrite ? "completed" : "failed")")
    }

    private func saveConnectedWindowGeometry() {
        // Capture current window geometry. windowScene(_:didUpdate:…) does not
        // fire on simple window moves on Catalyst, so hide/terminate are important
        // chances to persist a position the user dragged the window to.
        // The visor scene must never contribute: its frame (or parked
        // off-screen origin) would poison the last-focused size that new
        // main windows cascade from.
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene,
                  !CatalystSceneDelegate.isVisorScene(scene) else { continue }
            if SettingsWindowController.shared.owns(scene) {
                SettingsWindowController.shared.saveFrame(of: windowScene)
                continue
            }
            let frame = windowScene.effectiveGeometry.systemFrame
            WindowSizeManager.shared.updateWindowFrame(frame)
        }
    }

    // MARK: - URL Handling

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        return Self.routeAutomationURL(url, source: "appDelegate.open")
    }

    /// Shared by the app-, scene- and AppleScript-level entry points. Handles
    /// ssh://, mosh://, and file URLs (`odoc` from Finder/BBEdit → local shell
    /// at that folder, or at a file's parent). Returns false for anything else;
    /// true also covers a delivery the coordinator suppressed as a duplicate.
    @discardableResult
    static func routeAutomationURL(_ url: URL, source: String, deliveredTo scene: UIWindowScene? = nil) -> Bool {
        if let components = SSHURLParser.parse(url) {
            logger.info("[urlopen] route source=\(source, privacy: .public) kind=ssh")
            AppIntentCoordinator.shared.depositURLRequest(.openSSH(components), source: source, deliveredTo: scene)
            return true
        }

        if let components = MoshURLParser.parse(url) {
            logger.info("[urlopen] route source=\(source, privacy: .public) kind=mosh")
            AppIntentCoordinator.shared.depositURLRequest(.openMosh(components), source: source, deliveredTo: scene)
            return true
        }

        if let directory = shellDirectory(for: url) {
            logger.info("[urlopen] route source=\(source, privacy: .public) kind=folder path=\(directory, privacy: .private)")
            AppIntentCoordinator.shared.depositURLRequest(
                .openLocalShell(directory: directory, command: nil),
                source: source,
                deliveredTo: scene
            )
            return true
        }

        logger.info("[urlopen] route source=\(source, privacy: .public) kind=unhandled scheme=\(url.scheme ?? "-", privacy: .public)")
        return false
    }

    /// A folder opens a shell at itself, a file at its parent. `hasDirectoryPath`
    /// is lexical, so a LaunchServices folder URL still classifies when the
    /// sandbox refuses the stat. Returns nil for anything we won't open, which
    /// lets the caller fall back to its own handling.
    private static func shellDirectory(for url: URL) -> String? {
        guard url.isFileURL else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        if url.isExistingDirectory || url.hasDirectoryPath { return url.path }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        // Only the standalone build embeds the shell helper, so elsewhere a
        // file can't become a local shell — leave it to the file-open path.
        #if STANDALONE
        return url.deletingLastPathComponent().path
        #else
        return nil
        #endif
    }

    // MARK: - Scene Configuration

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = CatalystSceneDelegate.self
        return config
    }

    // MARK: - Menu Customization
    // On macOS 26+ (macCatalyst 26.0): SwiftUI Commands handle most menu items (see AppCommands.swift)
    // On macOS 15 and earlier: We build all menus manually using UIMenuBuilder
    //
    // This delegate always handles items that need UIKit integration:
    // - About dialog with NSAttributedString credits
    // - Quit confirmation with UIAlertController
    // - Font menu removal to prevent Cmd-T conflict

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)

        guard builder.system == .main else { return }

        // CRITICAL: Remove Font menu to prevent Cmd-T "Show Fonts" conflict
        // This is required even with SwiftUI Commands because the system Font menu
        // takes priority on older macOS versions
        builder.remove(menu: .font)

        // Determine which selectors to use based on macOS version
        // On macOS 26+: CatalystAppDelegate methods work (proper responder chain)
        // On older macOS: Use UIApplication extension methods (always in responder chain)
        let aboutSelector: Selector
        let closeSelector: Selector
        let quitSelector: Selector

        if #available(macCatalyst 26.0, *) {
            aboutSelector = #selector(showAbout(_:))
            closeSelector = #selector(handleClose(_:))
#if CMD_Q_INTERCEPT
            quitSelector = #selector(handleQuit(_:))
            #endif
        } else {
            aboutSelector = #selector(UIApplication.ghostty_showAbout(_:))
            closeSelector = #selector(UIApplication.ghostty_close(_:))
#if CMD_Q_INTERCEPT
            quitSelector = #selector(UIApplication.ghostty_quit(_:))
            #endif
        }

        // Replace About menu item with custom About dialog
        builder.replaceChildren(ofMenu: .about) { _ in
            let aboutCommand = UICommand(
                title: "About Rootshell",
                action: aboutSelector
            )
            return [aboutCommand]
        }

        #if STANDALONE
        let updates = UpdateManager.shared
        let checkForUpdatesMenu = UIMenu(
            title: "",
            options: .displayInline,
            children: [
                UICommand(
                    title: updates.actionTitle,
                    action: #selector(UIApplication.ghostty_checkForUpdates(_:)),
                    attributes: updates.canCheckForUpdates ? [] : .disabled
                )
            ]
        )
        builder.insertSibling(checkForUpdatesMenu, afterMenu: .about)
        #endif

        // CRITICAL: Replace Close command (Cmd-W) to close tabs instead of windows
        // System default closes the entire window - we want to close tabs/splits first
        //
        // The key equivalent follows the close_tab keybind. AppKit dispatches
        // menu key equivalents before any responder UIKeyCommand, so a fixed
        // Cmd-W here would swallow bindings that remap it (e.g. an imported
        // `keybind = cmd+w=text:\x1Bw`). No key equivalent while a shortcut is
        // being recorded or a remote screen takes the shortcuts, so the
        // physical chord reaches that responder.
        let closeTitle = String(localized: "Close Tab")
        let suppressShortcuts = MenuShortcutState.shared.isRecordingCapture
            || MenuShortcutState.shared.releasesCommandShortcuts
            || MenuShortcutState.shared.forwardsShortcutsToRemoteScreen
        let closeCommand = suppressShortcuts
            ? UICommand(title: closeTitle, action: closeSelector)
            : keybindMenuCommand(title: closeTitle, action: closeSelector, keybind: .close_tab)
        let reopenTitle = String(localized: "Reopen Closed Tab")
        let reopenSelector = #selector(UIApplication.menuReopenClosedTab(_:))
        let attributes: UIMenuElement.Attributes = ClosedLocalTabs.shared.canReopen ? [] : .disabled
        let reopenCommand = suppressShortcuts
            ? UICommand(title: reopenTitle, action: reopenSelector, attributes: attributes)
            : keybindMenuCommand(title: reopenTitle, action: reopenSelector, keybind: .reopen_closed_tab,
                                 attributes: attributes)
        builder.replaceChildren(ofMenu: .close) { _ in
            [closeCommand, reopenCommand]
        }

        // Rootshell is not document-based. The default Catalyst Document menu
        // contains Duplicate/Move/Rename/Export, and Duplicate owns Cmd+Shift+S,
        // which hides the tmux Sessions shortcut from our Tabs menu.
        builder.remove(menu: .document)

        // Replace Quit command (Cmd-Q) to show confirmation when tabs are open
        #if CMD_Q_INTERCEPT
        builder.replaceChildren(ofMenu: .quit) { _ in
            let quitCommand = UIKeyCommand(
                title: String(localized: "Quit Rootshell"),
                action: quitSelector,
                input: "q",
                modifierFlags: [.command]
            )
            return [quitCommand]
        }
        #endif

        releaseClaimedSystemKeyEquivalents(builder)
        releaseRemoteScreenSystemKeyEquivalents(builder)

        // On macOS 26+ (macCatalyst 26.0): SwiftUI Commands handle the rest
        if #available(macCatalyst 26.0, *) {
            return
        }

        // Legacy (macOS 15 and earlier): Build all menus manually.
        //
        // CRITICAL: UIKit silently refuses to insert a menu holding a key
        // equivalent a system menu already owns, dropping the whole menu. Format >
        // Text owns ⌘{ / ⌘} (Align Left/Right), which killed the entire Tabs menu,
        // and Find owns ⇧⌘G (Find Previous), which killed the View toggles. Neither
        // menu is meaningful in a terminal.
        builder.remove(menu: .format)
        builder.remove(menu: .find)

        buildFileMenu(builder)
        buildEditMenu(builder)
        buildViewMenuItems(builder)
        // Each custom menu anchors to `.view`, a system menu, rather than to the
        // previously inserted custom one, so one failed lookup cannot silently
        // drop every menu after it. Reverse order gives View, Terminal, Shell, Tabs.
        buildTabsMenu(builder)
        buildShellMenu(builder)
        buildTerminalMenu(builder)
    }

    // MARK: - Stock Menu Key Equivalents

    /// Stock menus whose items are all system-provided.
    private static let systemKeyEquivalentMenus: [UIMenu.Identifier] = [
        .hide, .quit, .open, .minimizeAndZoom, .fullscreen, .help,
    ]

    /// Stock Edit menus, where only MenuKeyEquivalentPolicy.editSelectors are
    /// touched so rootshell's own Edit commands keep their shortcuts.
    private static let editKeyEquivalentMenus: [UIMenu.Identifier] = [
        .undoRedo, .standardEdit,
    ]

    /// Drop the key equivalent from stock menu items (Quit, Hide, Minimize,
    /// Paste, …) whose chord a keybind has claimed. AppKit dispatches menu key
    /// equivalents before any responder UIKeyCommand, so an item keeping a
    /// rebound chord swallows the binding. Unclaimed chords are untouched.
    private func releaseClaimedSystemKeyEquivalents(_ builder: UIMenuBuilder) {
        MenuShortcutState.shared.releasedStockCommands.removeAll()
        let identifiers = MenuShortcutState.shared.releasesCommandShortcuts
            ? Self.remoteScreenReleasedMenus : Self.systemKeyEquivalentMenus
        for identifier in identifiers {
            releaseClaimedKeyEquivalents(in: identifier, builder, onlyEditSelectors: false)
        }
        for identifier in Self.editKeyEquivalentMenus {
            releaseClaimedKeyEquivalents(in: identifier, builder, onlyEditSelectors: true)
        }
    }

    private func releaseClaimedKeyEquivalents(
        in identifier: UIMenu.Identifier,
        _ builder: UIMenuBuilder,
        onlyEditSelectors: Bool
    ) {
        guard let menu = builder.menu(for: identifier) else { return }
        builder.replace(menu: identifier, with: releasingClaimedKeyEquivalents(
            in: menu, onlyEditSelectors: onlyEditSelectors))
    }

    private func releasingClaimedKeyEquivalents(in menu: UIMenu, onlyEditSelectors: Bool) -> UIMenu {
        menu.replacingChildren(menu.children.compactMap { element -> UIMenuElement? in
            if let submenu = element as? UIMenu {
                return releasingClaimedKeyEquivalents(in: submenu, onlyEditSelectors: onlyEditSelectors)
            }
            guard let command = element as? UIKeyCommand, let action = command.action else { return element }
            let selector = NSStringFromSelector(action)
            if onlyEditSelectors, !MenuKeyEquivalentPolicy.editSelectors.contains(selector) {
                return element
            }
            // System Cancel stays physical. When swapping, release even
            // Quit/Hide/Minimize so Meta-Q/H/M reach the terminal.
            let menuState = MenuShortcutState.shared
            let reserved = command.modifierFlags == .command && (command.input == "." ||
                (!menuState.swapsCommandOption && ["q", "h", "m"].contains(command.input ?? "")))
            if menuState.releasesCommandShortcuts, command.modifierFlags.contains(.command), !reserved {
                // AppKit restores the Minimize equivalent if its item remains.
                if menuState.swapsCommandOption, MenuKeyEquivalentPolicy.appKitRekeyedSelectors.contains(selector) {
                    return nil
                }
                menuState.releasedStockCommands.append(command)
                return commandWithoutKeyEquivalent(command, action: action)
            }
            guard let trigger = KeyTrigger(uiKeyCommand: command) else { return element }
            // Menus spell Shift+symbol chords as the symbol (Help is Cmd+?),
            // while bindings may use either form (cmd+shift+slash).
            let owners = KeybindManager.shared.activeBindings.filter { binding in
                guard binding.action.isAvailableForVisorDispatch,
                      let first = binding.sequence.first else { return false }
                return first == trigger || first.shiftedSymbolEquivalent == trigger
            }
            switch MenuKeyEquivalentPolicy.resolution(
                selector: selector,
                owners: owners.map { $0.action.rawValue },
                leadsSequence: owners.contains { $0.sequence.isSequence }
                    || menuState.editSequenceCompletions.contains(trigger),
                isRecording: menuState.isRecordingCapture
            ) {
            case .keep:
                return element
            case .remove:
                logger.info("Removing menu item \(command.title) to release \(trigger.description)")
                return nil
            case .releaseKeyEquivalent:
                break
            }
            logger.info("Releasing \(trigger.description) from menu item \(command.title)")
            return commandWithoutKeyEquivalent(command, action: action)
        })
    }

    private func commandWithoutKeyEquivalent(_ command: UIKeyCommand, action: Selector) -> UICommand {
        UICommand(
            title: command.title,
            image: command.image,
            action: action,
            propertyList: command.propertyList,
            alternates: command.alternates,
            discoverabilityTitle: command.discoverabilityTitle,
            attributes: command.attributes,
            state: command.state
        )
    }

    // MARK: - Legacy Menu Builders (pre-macOS 26)

    /// Items that keep their fixed chord while a remote screen takes the
    /// shortcuts: the capture toggle, and ⌘. which only the menu receives.
    private static let remoteScreenKeptMenuActions: Set<Selector> = [
        #selector(UIApplication.ghostty_toggleMouseCapture(_:)),
        #selector(UIApplication.ghostty_systemCancel(_:)),
    ]

    /// Legacy menus carry fixed chords, so drop them like the SwiftUI rail
    /// does while MenuShortcutState forwards shortcuts to a remote screen.
    /// Stock menus whose enabled items (Quit, Hide, Minimize, Settings, …)
    /// would otherwise act here instead of reaching the remote screen.
    private static let remoteScreenReleasedMenus: [UIMenu.Identifier] =
        systemKeyEquivalentMenus + [.preferences, .toolbar, .sidebar, .print]

    private func releaseRemoteScreenSystemKeyEquivalents(_ builder: UIMenuBuilder) {
        guard MenuShortcutState.shared.forwardsShortcutsToRemoteScreen else { return }
        for identifier in Self.remoteScreenReleasedMenus {
            guard let menu = builder.menu(for: identifier) else { continue }
            builder.replace(menu: identifier, with: releasingPaneKeyEquivalents(menu))
        }
    }

    private func releasingPaneKeyEquivalents(_ menu: UIMenu) -> UIMenu {
        menu.replacingChildren(releasingPaneKeyEquivalents(menu.children))
    }

    private func releasingPaneKeyEquivalents(_ elements: [UIMenuElement]) -> [UIMenuElement] {
        let remote = MenuShortcutState.shared.forwardsShortcutsToRemoteScreen
        guard remote || MenuShortcutState.shared.releasesCommandShortcuts else { return elements }
        return elements.map { element in
            if let menu = element as? UIMenu {
                return releasingPaneKeyEquivalents(menu)
            }
            guard let command = element as? UIKeyCommand, let action = command.action else { return element }
            if remote {
                if Self.remoteScreenKeptMenuActions.contains(action) { return element }
            } else if !command.modifierFlags.contains(.command) || action == #selector(UIApplication.ghostty_systemCancel(_:)) {
                return element
            }
            return commandWithoutKeyEquivalent(command, action: action)
        }
    }
    // NOTE: Menu shortcuts shown here are defaults. Actual keyboard input is handled
    // by KeybindCommandGenerator which respects user customizations from KeybindManager.
    // The menu display shows default shortcuts even when customized, but the actual
    // behavior follows KeybindManager settings.

    private func buildFileMenu(_ builder: UIMenuBuilder) {
        let newLocalShell = UIKeyCommand(
            title: String(localized: "New Tab"),
            action: #selector(UIApplication.ghostty_newLocalShell(_:)),
            input: "t",
            modifierFlags: [.command]
        )

        // A focused file editor in the key window saves on ⌘S instead.
        let newTab: UICommand = MenuShortcutState.shared.reservesForEditorSave(
            input: MenuShortcutState.saveChordInput, modifiers: MenuShortcutState.saveChordModifiers)
            ? UICommand(title: String(localized: "Open Connections"), action: #selector(UIApplication.ghostty_newTab(_:)))
            : UIKeyCommand(
                title: String(localized: "Open Connections"),
                action: #selector(UIApplication.ghostty_newTab(_:)),
                input: "s",
                modifierFlags: [.command]
            )

        let newWindow = UIKeyCommand(
            title: String(localized: "New Window"),
            action: #selector(UIApplication.ghostty_newWindow(_:)),
            input: "n",
            modifierFlags: [.command]
        )

        let duplicateSshTab = UIKeyCommand(
            title: String(localized: "Duplicate Focused Tab"),
            action: #selector(UIApplication.ghostty_duplicateSshTab(_:)),
            input: "R",
            modifierFlags: [.command, .shift]
        )

        let openInFolder = keybindMenuCommand(
            title: String(localized: "Open in Folder…"),
            action: #selector(UIApplication.menuOpenInFolder(_:)),
            keybind: .open_in_folder
        )
        let fileManager = keybindMenuCommand(
            title: String(localized: "File Manager"),
            action: #selector(UIApplication.menuToggleFileManager(_:)),
            keybind: .toggle_file_manager
        )

        var sceneItems: [UIMenuElement] = [newLocalShell, newTab, newWindow, duplicateSshTab, openInFolder, fileManager]
        #if !CHINA_BUILD && STANDALONE
        sceneItems.append(keybindMenuCommand(
            title: String(localized: "HTTP Capture"),
            action: #selector(UIApplication.menuToggleHTTPCapture(_:)),
            keybind: .toggle_http_capture
        ))
        #endif
        sceneItems.append(keybindMenuCommand(
            title: String(localized: "Agent Inbox"),
            action: #selector(UIApplication.menuToggleAgentInbox(_:)),
            keybind: .toggle_agent_inbox
        ))
        sceneItems.append(keybindMenuCommand(
            title: String(localized: "Git Diff"),
            action: #selector(UIApplication.menuToggleGitDiff(_:)),
            keybind: .toggle_git_diff
        ))
        sceneItems.append(keybindMenuCommand(
            title: String(localized: "Image Gallery"),
            action: #selector(UIApplication.menuToggleImageGallery(_:)),
            keybind: .toggle_image_gallery
        ))
        builder.replaceChildren(ofMenu: .newScene) { _ in releasingPaneKeyEquivalents(sceneItems) }
    }

    /// A menu item carrying the action's current single-chord binding, unless
    /// that chord also starts a sequence that must reach KeySequenceTracker.
    private func keybindMenuCommand(title: String, action: Selector, keybind: KeybindAction,
                                    attributes: UIMenuElement.Attributes = []) -> UICommand {
        if let sequence = KeybindManager.shared.sequence(for: keybind),
           !sequence.isSequence, let trigger = sequence.first,
           !KeybindManager.shared.isSequencePrefix(trigger),
           !MenuShortcutState.shared.reservesForEditorSave(input: trigger.uiKeyInput, modifiers: trigger.uiModifierFlags) {
            return UIKeyCommand(title: title, action: action, input: trigger.uiKeyInput,
                                modifierFlags: trigger.uiModifierFlags, attributes: attributes)
        }
        return UICommand(title: title, action: action, attributes: attributes)
    }

    private func buildEditMenu(_ builder: UIMenuBuilder) {
        let clearScreen = UIKeyCommand(
            title: String(localized: "Clear Screen"),
            action: #selector(UIApplication.ghostty_clearScreen(_:)),
            input: "k",
            modifierFlags: [.command]
        )

        let find = UIKeyCommand(
            title: String(localized: "Find"),
            action: #selector(UIApplication.ghostty_find(_:)),
            input: "f",
            modifierFlags: [.command]
        )

        let clipboardManager = UIKeyCommand(
            title: String(localized: "Clipboard Manager"),
            action: #selector(UIApplication.ghostty_toggleClipboardManager(_:)),
            input: "c",
            modifierFlags: [.command, .shift]
        )

        let editMenu = UIMenu(title: "", options: .displayInline, children: [clearScreen, find, clipboardManager])
        builder.insertChild(releasingPaneKeyEquivalents(editMenu), atEndOfMenu: .edit)
    }

    private func buildViewMenuItems(_ builder: UIMenuBuilder) {
        // Font size commands — injected into system View menu
        let increaseFont = UIKeyCommand(
            title: String(localized: "Increase Font Size"),
            action: #selector(UIApplication.ghostty_increaseFontSize(_:)),
            input: "+",
            modifierFlags: [.command]
        )

        let decreaseFont = UIKeyCommand(
            title: String(localized: "Decrease Font Size"),
            action: #selector(UIApplication.ghostty_decreaseFontSize(_:)),
            input: "-",
            modifierFlags: [.command]
        )

        let resetFont = UIKeyCommand(
            title: String(localized: "Reset Font Size"),
            action: #selector(UIApplication.ghostty_resetFontSize(_:)),
            input: "0",
            modifierFlags: [.command]
        )

        let fontGroup = UIMenu(title: "", options: .displayInline, children: [
            increaseFont, decreaseFont, resetFont
        ])

        // View toggles
        let toggleTabBar = UIKeyCommand(
            title: String(localized: "Toggle Top Tab Bar"),
            action: #selector(UIApplication.ghostty_toggleTabBar(_:)),
            input: "B",
            modifierFlags: [.command, .shift]
        )

        let toggleGroupMode = UIKeyCommand(
            title: String(localized: "Toggle Group Mode"),
            action: #selector(UIApplication.ghostty_toggleGroupMode(_:)),
            input: "g",
            modifierFlags: [.command, .shift]
        )

        let toggleBackgroundEffect = UIKeyCommand(
            title: String(localized: "Toggle Background Effect"),
            action: #selector(UIApplication.ghostty_toggleBackgroundEffect(_:)),
            input: "U",
            modifierFlags: [.command, .shift]
        )

        let toggleThemePicker = keybindMenuCommand(
            title: String(localized: "Toggle Theme Picker"),
            action: #selector(UIApplication.ghostty_toggleThemePicker(_:)),
            keybind: .toggle_theme_picker
        )

        let toggleTransparency = UIKeyCommand(
            title: String(localized: "Toggle Transparency"),
            action: #selector(UIApplication.ghostty_toggleTransparency(_:)),
            input: "u",
            modifierFlags: [.command]
        )

        let toggleTitleBar = UIKeyCommand(
            title: String(localized: "Toggle Title Bar"),
            action: #selector(UIApplication.ghostty_toggleTitleBar(_:)),
            input: "h",
            modifierFlags: [.command, .shift]
        )

        // Checked menu item: RedactionManager posts a menu rebuild whenever
        // its state changes, so the checkmark stays current.
        let toggleAutoRedact = UIKeyCommand(
            title: String(localized: "Auto-Redact"),
            action: #selector(UIApplication.ghostty_toggleAutoRedact(_:)),
            input: "r",
            modifierFlags: [.command, .control],
            state: RedactionManager.shared.isEnabled ? .on : .off
        )

        let toggleGroup = UIMenu(title: "", options: .displayInline, children: [
            toggleTabBar, toggleGroupMode, toggleBackgroundEffect, toggleThemePicker, toggleTransparency, toggleTitleBar, toggleAutoRedact
        ])

        builder.insertChild(releasingPaneKeyEquivalents(fontGroup), atEndOfMenu: .view)
        builder.insertChild(releasingPaneKeyEquivalents(toggleGroup), atEndOfMenu: .view)
    }

    private func buildTerminalMenu(_ builder: UIMenuBuilder) {
        // Split creation commands
        let splitRight = UIKeyCommand(
            title: String(localized: "Split Right"),
            action: #selector(UIApplication.ghostty_splitRight(_:)),
            input: "d",
            modifierFlags: [.command]
        )

        let splitDown = UIKeyCommand(
            title: String(localized: "Split Down"),
            action: #selector(UIApplication.ghostty_splitDown(_:)),
            input: "D",
            modifierFlags: [.command, .shift]
        )

        let splitCreateGroup = UIMenu(title: "", options: .displayInline, children: [
            splitRight, splitDown
        ])

        // Focus Split submenu (real submenu, not inline)
        let focusLeft = UIKeyCommand(
            title: String(localized: "Left"),
            action: #selector(UIApplication.ghostty_focusSplitLeft(_:)),
            input: UIKeyCommand.inputLeftArrow,
            modifierFlags: [.command, .alternate]
        )

        let focusRight = UIKeyCommand(
            title: String(localized: "Right"),
            action: #selector(UIApplication.ghostty_focusSplitRight(_:)),
            input: UIKeyCommand.inputRightArrow,
            modifierFlags: [.command, .alternate]
        )

        let focusUp = UIKeyCommand(
            title: String(localized: "Up"),
            action: #selector(UIApplication.ghostty_focusSplitUp(_:)),
            input: UIKeyCommand.inputUpArrow,
            modifierFlags: [.command, .alternate]
        )

        let focusDown = UIKeyCommand(
            title: String(localized: "Down"),
            action: #selector(UIApplication.ghostty_focusSplitDown(_:)),
            input: UIKeyCommand.inputDownArrow,
            modifierFlags: [.command, .alternate]
        )

        let focusSplitSubmenu = UIMenu(
            title: String(localized: "Focus Split"),
            children: [focusLeft, focusRight, focusUp, focusDown]
        )

        let focusSplitGroup = UIMenu(title: "", options: .displayInline, children: [
            focusSplitSubmenu
        ])

        // Split management commands
        let toggleZoom = UIKeyCommand(
            title: String(localized: "Toggle Split Zoom"),
            action: #selector(UIApplication.ghostty_toggleSplitZoom(_:)),
            input: "Z",
            modifierFlags: [.command, .shift]
        )

        let equalize = UIKeyCommand(
            title: String(localized: "Equalize Splits"),
            action: #selector(UIApplication.ghostty_equalizeSplits(_:)),
            input: "E",
            modifierFlags: [.command, .shift]
        )

        let splitManageGroup = UIMenu(title: "", options: .displayInline, children: [
            toggleZoom, equalize,
            UICommand(title: String(localized: "Choose Pane to Zoom"),
                      action: #selector(UIApplication.ghostty_choosePaneToZoom(_:))),
            UICommand(title: String(localized: "Choose Pane to Swap"),
                      action: #selector(UIApplication.ghostty_choosePaneToSwap(_:)))
        ])

        // Scroll commands
        let scrollPageUp = UIKeyCommand(
            title: String(localized: "Scroll Page Up"),
            action: #selector(UIApplication.ghostty_scrollPageUp(_:)),
            input: UIKeyCommand.inputPageUp,
            modifierFlags: [.shift]
        )

        let scrollPageDown = UIKeyCommand(
            title: String(localized: "Scroll Page Down"),
            action: #selector(UIApplication.ghostty_scrollPageDown(_:)),
            input: UIKeyCommand.inputPageDown,
            modifierFlags: [.shift]
        )

        let scrollToTop = UIKeyCommand(
            title: String(localized: "Scroll to Top"),
            action: #selector(UIApplication.ghostty_scrollToTop(_:)),
            input: UIKeyCommand.inputHome,
            modifierFlags: [.shift]
        )

        let scrollToBottom = UIKeyCommand(
            title: String(localized: "Scroll to Bottom"),
            action: #selector(UIApplication.ghostty_scrollToBottom(_:)),
            input: UIKeyCommand.inputEnd,
            modifierFlags: [.shift]
        )

        let scrollGroup = UIMenu(title: "", options: .displayInline, children: [
            scrollPageUp, scrollPageDown, scrollToTop, scrollToBottom
        ])

        // Toggle Compose
        // ⇧⌘K, matching the toggle_compose default. This read ⇧⌘C, which both
        // misreported the shortcut and collided with the Edit menu's Clipboard
        // Manager, silently dropping the whole Terminal menu.
        let toggleCompose = UIKeyCommand(
            title: String(localized: "Toggle Compose"),
            action: #selector(UIApplication.ghostty_toggleCompose(_:)),
            input: "k",
            modifierFlags: [.command, .shift]
        )

        // Toggle Mouse Capture
        let toggleMouseCapture = UIKeyCommand(
            title: String(localized: "Toggle Mouse Capture"),
            action: #selector(UIApplication.ghostty_toggleMouseCapture(_:)),
            input: "M",
            modifierFlags: [.command, .shift]
        )

        let composeGroup = UIMenu(title: "", options: .displayInline, children: [
            toggleCompose, toggleMouseCapture
        ])

        // Cmd+Period never reaches responder UIKeyCommands or press events on
        // Catalyst — a menu key equivalent (like Xcode's ⌘. Stop item) is the
        // one rail that receives AND consumes the reserved chord. The handler
        // dispatches a cmd+period keybind first and falls back to sending
        // Escape.
        let sendEscape = UIKeyCommand(
            title: String(localized: "Send Escape"),
            action: #selector(UIApplication.ghostty_systemCancel(_:)),
            input: ".",
            modifierFlags: [.command]
        )

        let systemCancelGroup = UIMenu(title: "", options: .displayInline, children: [
            sendEscape
        ])

        // Floating panes (Rex, tmux 3.8), for the focused pane; disabled on any other.
        let floatingGroup = UIMenu(title: "", options: .displayInline, children: [
            UIMenu(title: String(localized: "Floating Panes"), image: UIImage(systemName: "macwindow.on.rectangle"), children: [
                UICommand(title: String(localized: "New Floating Pane"),
                          action: #selector(Ghostty.TerminalView.menuNewFloatingPane(_:))),
                UICommand(title: String(localized: "Float or Dock Pane"),
                          action: #selector(Ghostty.TerminalView.menuFloatPane(_:))),
                UICommand(title: String(localized: "Minimize or Show Floating Pane"),
                          action: #selector(Ghostty.TerminalView.menuToggleFloatingPaneMinimized(_:))),
                UICommand(title: String(localized: "Minimize or Show All Floating Panes"),
                          action: #selector(Ghostty.TerminalView.menuToggleAllFloatingPanesMinimized(_:))),
                UICommand(title: String(localized: "Show Minimized Floating Panes"),
                          action: #selector(Ghostty.TerminalView.menuShowFloatingPanes(_:))),
            ]),
        ])

        let terminalMenu = UIMenu(
            title: String(localized: "Terminal"),
            identifier: UIMenu.Identifier("com.rootshell.terminal"),
            children: [splitCreateGroup, focusSplitGroup, splitManageGroup, floatingGroup, scrollGroup, composeGroup, systemCancelGroup]
        )

        builder.insertSibling(releasingPaneKeyEquivalents(terminalMenu), afterMenu: .view)
    }

    private func buildShellMenu(_ builder: UIMenuBuilder) {
        let browseHosts = UIKeyCommand(
            title: String(localized: "Browse Hosts"),
            action: #selector(UIApplication.ghostty_browseHosts(_:)),
            input: "b",
            modifierFlags: [.command]
        )

        let browseProfiles = UIKeyCommand(
            title: String(localized: "Browse Profiles"),
            action: #selector(UIApplication.ghostty_browseProfiles(_:)),
            input: "p",
            modifierFlags: [.command, .shift]
        )

        #if !CHINA_BUILD
        let aiAgent = UIKeyCommand(
            title: String(localized: "AI Agent"),
            action: #selector(UIApplication.ghostty_toggleAIAgent(_:)),
            input: "i",
            modifierFlags: .command
        )

        let voiceAgent = UIKeyCommand(
            title: String(localized: "Voice Agent"),
            action: #selector(UIApplication.ghostty_toggleVoiceAgent(_:)),
            input: "v",
            modifierFlags: [.command, .shift]
        )

        let dictation = UIKeyCommand(
            title: String(localized: "Dictation"),
            action: #selector(UIApplication.ghostty_toggleDictation(_:)),
            input: "r",
            modifierFlags: [.command, .alternate]
        )
        #endif

        let settings = UIKeyCommand(
            title: String(localized: "Settings..."),
            action: #selector(UIApplication.ghostty_openSettings(_:)),
            input: ",",
            modifierFlags: [.command]
        )

        let quickSettings: UICommand
        if let sequence = KeybindManager.shared.sequence(for: .toggle_quick_settings),
           !sequence.isSequence, let trigger = sequence.first {
            quickSettings = UIKeyCommand(
                title: String(localized: "Quick Settings…"),
                action: #selector(UIApplication.menuToggleQuickSettings(_:)),
                input: trigger.uiKeyInput,
                modifierFlags: trigger.uiModifierFlags
            )
        } else {
            quickSettings = UICommand(title: String(localized: "Quick Settings…"),
                                      action: #selector(UIApplication.menuToggleQuickSettings(_:)))
        }

        #if !CHINA_BUILD
        let shellMenu = UIMenu(
            title: String(localized: "Shell"),
            identifier: UIMenu.Identifier("com.rootshell.shell"),
            children: [browseHosts, browseProfiles, aiAgent, voiceAgent, dictation, settings, quickSettings]
        )
        #else
        let shellMenu = UIMenu(
            title: String(localized: "Shell"),
            identifier: UIMenu.Identifier("com.rootshell.shell"),
            children: [browseHosts, browseProfiles, settings, quickSettings]
        )
        #endif

        builder.insertSibling(releasingPaneKeyEquivalents(shellMenu), afterMenu: .view)
    }

    private func buildTabsMenu(_ builder: UIMenuBuilder) {
        let toggleTabSwitcher = UIKeyCommand(
            title: String(localized: "Toggle Vertical Tab Bar"),
            action: #selector(UIApplication.ghostty_toggleTabSwitcher(_:)),
            input: "\\",
            modifierFlags: [.command, .shift]
        )

        let previousTab = UIKeyCommand(
            title: String(localized: "Previous Tab"),
            action: #selector(UIApplication.ghostty_previousTab(_:)),
            input: "{",
            modifierFlags: [.command]
        )

        let nextTab = UIKeyCommand(
            title: String(localized: "Next Tab"),
            action: #selector(UIApplication.ghostty_nextTab(_:)),
            input: "}",
            modifierFlags: [.command]
        )

        let tmuxSessions = UIKeyCommand(
            title: String(localized: "Sessions & Workspaces"),
            action: #selector(UIApplication.ghostty_showTmuxSessions(_:)),
            input: "s",
            modifierFlags: [.command, .shift]
        )

        let discoverSessions = UIKeyCommand(
            title: String(localized: "Discover Sessions"),
            action: #selector(UIApplication.ghostty_discoverSessions(_:)),
            input: "s",
            modifierFlags: [.command, .control]
        )

        let detachSession = UICommand(
            title: String(localized: "Detach Session"),
            action: #selector(UIApplication.ghostty_detachSession(_:))
        )

        let detachOtherClients = UIKeyCommand(
            title: String(localized: "Detach Other Clients"),
            action: #selector(UIApplication.ghostty_detachOtherClients(_:)),
            input: "x",
            modifierFlags: [.command, .shift]
        )

        let toggleTabExpose = UIKeyCommand(
            title: String(localized: "Tab Exposé"),
            action: #selector(UIApplication.ghostty_toggleTabExpose(_:)),
            input: "a",
            modifierFlags: [.command, .shift]
        )

        let previousGroup = UIKeyCommand(
            title: String(localized: "Previous Group"),
            action: #selector(UIApplication.ghostty_previousGroup(_:)),
            input: "[",
            modifierFlags: [.command, .alternate]
        )

        let nextGroup = UIKeyCommand(
            title: String(localized: "Next Group"),
            action: #selector(UIApplication.ghostty_nextGroup(_:)),
            input: "]",
            modifierFlags: [.command, .alternate]
        )

        let navGroup = UIMenu(title: "", options: .displayInline, children: [
            toggleTabSwitcher, toggleTabExpose, previousTab, nextTab, previousGroup, nextGroup, tmuxSessions,
            discoverSessions, detachSession, detachOtherClients
        ])

        // Tab selection (1-9), each with its own action (see ghostty_selectTabN).
        let tabSelectors: [Selector] = [
            #selector(UIApplication.ghostty_selectTab1(_:)),
            #selector(UIApplication.ghostty_selectTab2(_:)),
            #selector(UIApplication.ghostty_selectTab3(_:)),
            #selector(UIApplication.ghostty_selectTab4(_:)),
            #selector(UIApplication.ghostty_selectTab5(_:)),
            #selector(UIApplication.ghostty_selectTab6(_:)),
            #selector(UIApplication.ghostty_selectTab7(_:)),
            #selector(UIApplication.ghostty_selectTab8(_:)),
            #selector(UIApplication.ghostty_selectTab9(_:)),
        ]
        let tabCommands: [UIKeyCommand] = (1...9).map { index in
            UIKeyCommand(
                title: String(localized: "Tab \(index)"),
                action: tabSelectors[index - 1],
                input: String(index),
                modifierFlags: [.command]
            )
        }

        let tabSelectGroup = UIMenu(title: "", options: .displayInline, children: tabCommands)

        let tabsMenu = UIMenu(
            title: String(localized: "Tabs"),
            identifier: UIMenu.Identifier("com.rootshell.tabs"),
            children: [navGroup, tabSelectGroup]
        )

        builder.insertSibling(releasingPaneKeyEquivalents(tabsMenu), afterMenu: .view)
        // insertSibling reports nothing, and UIKit drops a whole menu whose key
        // equivalent a system menu owns. Without this the loss is invisible.
        if builder.menu(for: UIMenu.Identifier("com.rootshell.tabs")) == nil {
            logger.error("Tabs menu was rejected; check for a system key-equivalent conflict")
        }
    }

    // MARK: - About Dialog

    @objc private func showAbout(_ sender: Any?) {
        // Build credits as an attributed string
        let credits = NSMutableAttributedString()

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        paragraphStyle.paragraphSpacing = 8

        // Use NSColor for AppKit About panel (UIColor doesn't translate correctly)
        guard let nsColorClass = NSClassFromString("NSColor") as? NSObject.Type,
              let secondaryLabelColor = nsColorClass.value(forKey: "secondaryLabelColor") else {
            return
        }

        let normalAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11),
            .foregroundColor: secondaryLabelColor,
            .paragraphStyle: paragraphStyle
        ]

        let linkAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11),
            .link: URL(string: "https://www.rootshell.com")!,
            .paragraphStyle: paragraphStyle
        ]

        credits.append(NSAttributedString(string: "By Kit Knox\n", attributes: normalAttributes))
        credits.append(NSAttributedString(string: "www.rootshell.com\n\n", attributes: linkAttributes))
        credits.append(NSAttributedString(string: "Terminal emulator based on libghostty\nby Mitchell Hashimoto", attributes: normalAttributes))

        // Use dynamic Objective-C runtime to access NSApplication (not directly available in Catalyst)
        guard let nsAppClass = NSClassFromString("NSApplication") as? NSObject.Type else { return }
        guard let nsApp = nsAppClass.value(forKey: "sharedApplication") as? NSObject else { return }

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
        var options: [String: Any] = [
            "Credits": credits,
            "ApplicationName": "Rootshell",
            "ApplicationVersion": "\(version) (\(BuildInfo.date))"
        ]
        if let applicationIcon = AppIconManager.shared.makeMacCatalystAboutPanelIcon() {
            options["ApplicationIcon"] = applicationIcon
        }

        nsApp.perform(NSSelectorFromString("orderFrontStandardAboutPanelWithOptions:"), with: options)
    }

    // MARK: - Close and Quit Handling

    /// Close names what it closes: the Settings window when that is in front.
    override func validate(_ command: UICommand) {
        super.validate(command)
        guard command.action == #selector(handleClose(_:)) else { return }
        command.title = SettingsWindowController.shared.isKey
            ? String(localized: "Close Window")
            : String(localized: "Close Tab")
    }

    @objc private func handleClose(_ sender: Any?) {
        logger.info("CatalystAppDelegate.handleClose called")
        if SettingsWindowController.shared.closeIfKey() { return }
        // Route to responder chain - TerminalView.closeSplit will handle it
        let handled = UIApplication.shared.sendAction(
            #selector(Ghostty.TerminalView.closeSplit(_:)),
            to: nil,
            from: sender,
            for: nil
        )
        logger.info("CatalystAppDelegate.handleClose: sendAction returned \(handled)")
    }

    @objc private func handleQuit(_ sender: Any?) {
        logger.info("handleQuit called")

        // Check if there are open tabs
        let hasOpenTabs = SessionTracker.shared.hasOpenTabs
        let tabCount = SessionTracker.shared.totalTabCount

        guard hasOpenTabs else {
            logger.info("No open tabs, quitting immediately")
            performQuit()
            return
        }

        logger.info("Open tabs detected (\(tabCount)), showing confirmation")
        showQuitConfirmation(tabCount: tabCount)
    }

    private func showQuitConfirmation(tabCount: Int) {
        // Find active window scene for presenting alert
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let rootVC = windowScene.windows.first?.rootViewController else {
            logger.warning("Could not find window to present quit confirmation, quitting anyway")
            performQuit()
            return
        }

        let message = tabCount == 1
            ? "You have 1 open terminal. Are you sure you want to quit?"
            : "You have \(tabCount) open terminals. Are you sure you want to quit?"

        let alert = UIAlertController(
            title: "Quit Rootshell?",
            message: message,
            preferredStyle: .alert
        )

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))

        alert.addAction(UIAlertAction(title: "Quit", style: .destructive) { [weak self] _ in
            self?.performQuit()
        })

        // Find the topmost presented controller to avoid presentation conflicts
        var presenter = rootVC
        while let presented = presenter.presentedViewController {
            presenter = presented
        }

        presenter.present(alert, animated: true)
    }

    private func performQuit() {
        logger.info("Performing quit")

        // Stop helper process first
        HelperConnection.shared.stopHelper()

        // Request destruction of all scene sessions first
        for session in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).map({ $0.session }) {
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
        }

        // Use NSRunningApplication.current.terminate() for clean app termination
        // This properly goes through the app lifecycle unlike NSApplication.terminate
        // which doesn't always work correctly in Mac Catalyst
        guard let nsRunningAppClass = NSClassFromString("NSRunningApplication") as? NSObject.Type,
              let currentApp = nsRunningAppClass.value(forKey: "currentApplication") as? NSObject else {
            logger.error("Could not access NSRunningApplication to quit")
            return
        }

        currentApp.perform(NSSelectorFromString("terminate"))
    }

}

// MARK: - Window notifications

/// Waits for an AppKit window notification whose window passes `matches`,
/// then runs `perform` once with that window, or with nil after `fallback`.
@MainActor
final class WindowNotificationWaiter {
    /// Posted inside a new window's order-in, before anything draws, when it
    /// opens as the key window.
    static let orderedIn = ["NSWindowDidBecomeKeyNotification", "NSWindowDidBecomeMainNotification"]

    private var observers: [NSObjectProtocol] = []
    private let matches: (NSObject) -> Bool
    private var perform: ((NSObject?) -> Void)?

    init(
        names: [String],
        fallback: TimeInterval,
        matches: @escaping (NSObject) -> Bool,
        perform: @escaping (NSObject?) -> Void
    ) {
        self.matches = matches
        self.perform = perform
        for name in names {
            let observer = NotificationCenter.default.addObserver(
                forName: Notification.Name(name), object: nil, queue: nil
            ) { [weak self] notification in
                guard let window = notification.object as? NSObject else { return }
                MainActor.assumeIsolated {
                    guard let self, self.matches(window) else { return }
                    self.fire(window)
                }
            }
            observers.append(observer)
        }
        // Also keeps the waiter alive until it has run.
        DispatchQueue.main.asyncAfter(deadline: .now() + fallback) { self.fire(nil) }
    }

    /// Stops waiting without running `perform`.
    func cancel() {
        perform = nil
        removeObservers()
    }

    private func fire(_ window: NSObject?) {
        removeObservers()
        guard let perform else { return }
        self.perform = nil
        perform(window)
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }
}

// MARK: - Scene Delegate

/// Scene delegate for Catalyst windows. New (Cmd-N) windows are sized to the
/// last-focused window via `applyNewWindowCascadeGeometry`; launch-restored
/// windows are sized per-window from their saved frame in `MainView` and skip
/// the global path (see the `hasPendingRestoration` gate in `willConnectTo`).
class CatalystSceneDelegate: UIResponder, UIWindowSceneDelegate {

    static let minWindowSize = CGSize(width: 400, height: 300)

    /// True once any scene has become active — i.e. launch scene restoration
    /// is behind us. Distinguishes a cold-launch visor zombie (SwiftUI will
    /// still create the main scene on its own) from a Dock-click reopen that
    /// landed on the visor's session (nothing else will open a window).
    private(set) static var hasActivatedAnyScene = false

    /// A Dock-click reopen with no visible windows can be consumed by the
    /// visor's live-but-hidden scene session: UIKit either reconnects it
    /// (the zombie backstop destroys it) or just activates it (the hidden
    /// window never shows). Either way the user sees nothing open. When
    /// that happens with no regular scene connected, open a main window —
    /// the same nil-session activation Cmd-N uses.
    static func openMainWindowIfNoneConnected() {
        let hasRegularScene = UIApplication.shared.connectedScenes.contains {
            $0 is UIWindowScene && !isAuxiliaryScene($0)
        }
        guard !hasRegularScene else { return }
        logger.info("[urlopen] no regular scene; requesting main window \(AppIntentCoordinator.sceneSnapshot(), privacy: .public)")
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil, errorHandler: nil)
    }

    /// A scene that is not a terminal window: the visor or Settings.
    static func isAuxiliaryScene(_ scene: UIScene) -> Bool {
        isVisorScene(scene) || SettingsWindowController.shared.owns(scene)
    }

    /// The regular (terminal window) scene an external request should land
    /// in: key window first, then the active one, then any.
    static func preferredRegularScene() -> UIWindowScene? {
        let regularScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { !isAuxiliaryScene($0) }
        return regularScenes.first(where: { $0.keyWindow != nil })
            ?? regularScenes.first(where: { $0.activationState == .foregroundActive })
            ?? regularScenes.first
    }

    /// Makes a notification or other external event visibly open rootshell.
    /// UIKit activates the process for a notification response, but Catalyst
    /// does not reliably surface a hidden/minimized window. If no regular scene
    /// exists (for example, only the hidden visor survived), create one.
    static func activateMainWindowForExternalEvent(
        scene targetScene: UIWindowScene? = nil,
        uiKitActivationAlreadyRequested: Bool = false
    ) {
        guard let scene = targetScene.flatMap({ isAuxiliaryScene($0) ? nil : $0 })
                ?? preferredRegularScene() else {
            logger.info("External activation has no regular scene; opening a main window")
            UIApplication.shared.requestSceneSessionActivation(
                nil,
                userActivity: nil,
                options: nil,
                errorHandler: { error in
                    logger.error("External activation failed to open a main window: \(error.localizedDescription)")
                }
            )
            return
        }

        logger.info("External activation surfacing regular scene")
        bringToFront(scene, uiKitActivationAlreadyRequested: uiKitActivationAlreadyRequested)
    }

    /// Sets a window's frame. Catalyst skips the layout pass of every window
    /// after the launch's first, drawing it blank or offset until it is
    /// resized, so `forcingLayout` ends at the frame in two steps: one point
    /// off, then the frame itself.
    static func requestGeometry(
        _ frame: CGRect,
        for scene: UIWindowScene,
        forcingLayout: Bool = false,
        minimumHeight: CGFloat = minWindowSize.height
    ) {
        func request(_ frame: CGRect) {
            scene.requestGeometryUpdate(UIWindowScene.GeometryPreferences.Mac(systemFrame: frame)) { error in
                logger.warning("Window geometry update failed: \(error.localizedDescription)")
            }
        }
        guard forcingLayout else {
            request(frame)
            return
        }
        // Prime one point away from the minimum: a height below it is
        // rejected, the window never moves, and no layout pass follows.
        var primed = frame
        primed.size.height += frame.height - 1 >= minimumHeight ? -1 : 1
        // The last step once AppKit has resized to the first, a turn later so
        // the first's layout pass commits on its own. A window that does not
        // exist yet posts nothing: the fixed wait stands in. Watching starts
        // before the request, which AppKit may apply inside the call.
        _ = WindowNotificationWaiter(
            names: ["NSWindowDidResizeNotification"],
            fallback: 0.05,
            matches: { window in
                // frameMatches allows 1.5 points, which takes the target, one
                // point away, as well: the height must be the first step's.
                guard mayBeWindow(window, of: scene),
                      let height = (window.value(forKey: "frame") as? NSValue)?.cgRectValue.height
                else { return false }
                return abs(height - primed.height) < 0.5
                    && WindowAccessor.frameMatches(window, systemFrame: primed)
            }
        ) { window in
            if window != nil {
                DispatchQueue.main.async { request(frame) }
            } else {
                request(frame)
            }
        }
        request(primed)
    }

    /// Runs `body` once the scene's NSWindow is on screen: now if it already
    /// is, as it is ordered in if not, or after `fallback` if no order-in
    /// matches.
    static func whenWindowOnScreen(
        _ scene: UIWindowScene,
        fallback: TimeInterval,
        perform body: @escaping () -> Void
    ) {
        let isScenesWindow: (NSObject) -> Bool = {
            mayBeWindow($0, of: scene)
                && WindowAccessor.frameMatches($0, systemFrame: scene.effectiveGeometry.systemFrame)
        }
        let onScreen = WindowAccessor.applicationWindows().contains {
            ($0.value(forKey: "isVisible") as? Bool) == true && isScenesWindow($0)
        }
        if onScreen {
            body()
            return
        }
        _ = WindowNotificationWaiter(
            names: WindowNotificationWaiter.orderedIn,
            fallback: fallback,
            matches: isScenesWindow
        ) { _ in body() }
    }

    /// False when the window carries another scene's claim, so a window of the
    /// same frame cannot stand in for this scene's.
    static func mayBeWindow(_ window: NSObject, of scene: UIWindowScene) -> Bool {
        WindowAccessor.sceneSessionId(for: window).map { $0 == scene.session.persistentIdentifier } ?? true
    }

    /// Activates a connected scene and makes its window the key one.
    static func bringToFront(_ scene: UIWindowScene, uiKitActivationAlreadyRequested: Bool = false) {
        let window = WindowAccessor.nsWindow(forSceneSessionId: scene.session.persistentIdentifier)
        // Without its NSWindow, UIKit activation is the only way to raise it.
        if !uiKitActivationAlreadyRequested
            && (scene.activationState != .foregroundActive || window == nil) {
            UIApplication.shared.requestSceneSessionActivation(
                scene.session,
                userActivity: nil,
                options: nil,
                errorHandler: { error in
                    logger.error("Failed to activate scene: \(error.localizedDescription)")
                }
            )
        }

        // requestSceneSessionActivation alone can leave an AppKit window
        // miniaturized or hidden under Catalyst. Unhide the app and order the
        // NSWindow associated with this scene to the front as a backstop.
        guard let window,
              let nsApplicationClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let application = nsApplicationClass.value(forKey: "sharedApplication") as? NSObject
        else { return }

        _ = application.perform(NSSelectorFromString("unhide:"), with: nil)
        if (window.value(forKey: "miniaturized") as? Bool) == true {
            _ = window.perform(NSSelectorFromString("deminiaturize:"), with: nil)
        }
        _ = window.perform(NSSelectorFromString("makeKeyAndOrderFront:"), with: nil)
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        // Diagnostic: log the fields we use to detect the visor so we can
        // see what SwiftUI actually puts there if our match fails.
        let configName = session.configuration.name ?? "<nil>"
        let sceneActivityType = scene.userActivity?.activityType ?? "<nil>"
        let sceneActivityTitle = scene.userActivity?.title ?? "<nil>"
        let optionActivityType = connectionOptions.userActivities.first?.activityType ?? "<nil>"
        let optionActivityTitle = connectionOptions.userActivities.first?.title ?? "<nil>"
        logger.info("Scene willConnectTo — configName=\"\(configName)\", sceneActivityType=\"\(sceneActivityType)\", sceneActivityTitle=\"\(sceneActivityTitle)\", optionActivityType=\"\(optionActivityType)\", optionActivityTitle=\"\(optionActivityTitle)\"")

        #if STANDALONE
        // Launch backstop: once the visor has been summoned in a prior run,
        // the OS restores its UISceneSession at every launch. That restored
        // window is briefly an ordinary titled window and can steal key
        // status (dead Return key) or flash a small white window before our
        // deferred configure() can hide it. Rather than reactively recover
        // from that bad state, destroy the restored zombie outright — the
        // next summon's ensurePanel() recreates a fresh scene (the reliable
        // first-summon path). A live summon sets summonInFlight first, so we
        // only ever destroy a scene the OS restored on its own.
        let isPersistedVisorId = session.persistentIdentifier == VisorSceneLifecycle.persistedSceneId
        if (isPersistedVisorId || Self.isVisorScene(scene, connectionOptions: connectionOptions))
            && !VisorSceneLifecycle.summonInFlight {
            logger.info("Destroying restored zombie visor scene (no summon in flight)")
            // Mark the doomed session as the visor's so isVisorScene keeps
            // excluding it while the deferred destruction is pending (it may
            // have been recognized only via the persisted id).
            VisorSceneRegistry.shared.register(session: session)
            // Best-effort, ordering-neutral flash suppression before teardown.
            Self.suppressConnectingVisorWindow(for: windowScene)
            // Defer destruction: requesting it synchronously inside the scene's
            // own connection callback is reentrant and behaves inconsistently
            // on Catalyst. One runloop turn is harmless — we abandon the scene.
            // Past launch, this connection was UIKit's answer to a Dock-click
            // reopen — destroying it consumes the reopen, so make sure a main
            // window still appears. At cold launch SwiftUI creates the main
            // scene itself, so the fallback must not run there.
            let doomed = session
            let isPostLaunchReopen = Self.hasActivatedAnyScene
            DispatchQueue.main.async {
                UIApplication.shared.requestSceneSessionDestruction(doomed, options: nil)
                if isPostLaunchReopen {
                    Self.openMainWindowIfNoneConnected()
                }
            }
            return
        }
        #endif

        if SettingsWindowController.shared.adopt(windowScene, options: connectionOptions) {
            // Sized and placed by its controller; never a terminal window.
            return
        }

        if Self.isVisorScene(scene, connectionOptions: connectionOptions) {
            // Visor manages its own geometry via VisorController.animateIn.
            // Just register the session so save/restore callbacks skip it;
            // DO NOT call requestGeometryUpdate here — that pins the
            // scene's geometry preference and Catalyst will fight any
            // subsequent NSWindow.setFrame call from animateIn, leaving
            // the visor stuck at whatever size we requested.
            #if STANDALONE
            VisorSceneRegistry.shared.register(session: session)
            #endif
        } else {
            windowScene.sizeRestrictions?.minimumSize = Self.minWindowSize
            // Restore-phase signal, made authoritative at this point by the eager
            // `ensureStateLoaded()` in `didFinishLaunchingWithOptions`. Use the
            // REGULAR-window signal (not `hasPendingRestoration`): the saved state
            // always carries a `visor` entry that is claimed only when the visor is
            // summoned (never on App Store builds), so `hasPendingRestoration` stays
            // true for the whole session and would make every runtime new window
            // skip the last-focused cascade sizing below.
            let restoring = WindowStateManager.shared.hasPendingRegularWindowRestoration
            if restoring {
                // Pre-size the restored window to its saved frame NOW, before it
                // is first displayed, so it is BORN at the right size instead of
                // appearing at a default and then visibly resizing. Frames are
                // consumed in saved-file order; MainView re-confirms per-window
                // once its scene links (and does the blank-window nudge),
                // correcting the rare connect-order≠appear-order case. The single
                // global last-focused frame is NOT applied here (it would make
                // every restored window the same size).
                if let frame = WindowStateManager.shared.nextPendingRestoreFrame() {
                    let prefs = UIWindowScene.GeometryPreferences.Mac(systemFrame: frame)
                    windowScene.requestGeometryUpdate(prefs) { error in
                        logger.warning("Pre-size of restored window failed: \(error.localizedDescription)")
                    }
                    logger.info("Pre-sized restored window: \(Int(frame.width))x\(Int(frame.height))")
                }
            } else {
                applyNewWindowCascadeGeometry(to: windowScene)
            }
        }

        // Handle URLs that launched the app (cold start)
        handleURLContexts(connectionOptions.urlContexts, source: "scene.willConnect", scene: windowScene)
    }

    /// Detect the visor's UIScene. SwiftUI's `session.configuration.name`
    /// is undocumented for WindowGroups, so we probe several candidate
    /// sources. The VisorSceneRegistry layered detection covers cases
    /// where the SwiftUI-side fields don't expose the WindowGroup id at all.
    static func isVisorScene(_ scene: UIScene, connectionOptions: UIScene.ConnectionOptions? = nil) -> Bool {
        #if STANDALONE
        if VisorSceneRegistry.shared.isVisor(session: scene.session) { return true }
        #endif
        if let name = scene.session.configuration.name,
           name.localizedCaseInsensitiveContains("visor") {
            return true
        }
        if let activity = scene.userActivity, Self.isVisorActivity(activity) {
            return true
        }
        if let connectionOptions,
           connectionOptions.userActivities.contains(where: { Self.isVisorActivity($0) }) {
            return true
        }
        return false
    }

    private static func isVisorActivity(_ activity: NSUserActivity) -> Bool {
        if activity.activityType.localizedCaseInsensitiveContains("visor") { return true }
        if let title = activity.title, title.localizedCaseInsensitiveContains("visor") {
            return true
        }
        if let target = activity.targetContentIdentifier,
           target.localizedCaseInsensitiveContains("visor") {
            return true
        }
        return false
    }

    #if STANDALONE
    /// Slam the connecting (doomed) visor window's alpha to 0 so the OS can't
    /// composite a white frame in the runloop turn before its destruction
    /// lands. Alpha-only is pure NSWindow state — it does not touch ordering
    /// or styleMask, so it never deactivates the scene (the documented
    /// landmine for the hidden visor window during bring-up). Best-effort: if
    /// the window isn't claimable yet this is a no-op and the deferred
    /// destruction still fires within one runloop.
    private static func suppressConnectingVisorWindow(for windowScene: UIWindowScene) {
        guard let nsAppClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = nsAppClass.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject] else { return }
        let sessionId = windowScene.session.persistentIdentifier
        for window in windows where WindowAccessor.sceneSessionId(for: window) == sessionId {
            window.setValue(NSNumber(value: 0.0), forKey: "alphaValue")
        }
    }
    #endif

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        // Handle URLs opened while app is running
        handleURLContexts(URLContexts, source: "scene.openURLContexts", scene: scene as? UIWindowScene)
    }

    private func handleURLContexts(_ urlContexts: Set<UIOpenURLContext>, source: String, scene: UIWindowScene?) {
        for context in urlContexts {
            CatalystAppDelegate.routeAutomationURL(context.url, source: source, deliveredTo: scene)
        }
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene,
              SettingsWindowController.shared.owns(scene) else { return }
        SettingsWindowController.shared.prepareForDisplay(windowScene)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let isFirstActivation = !Self.hasActivatedAnyScene
        Self.hasActivatedAnyScene = true

        if Self.isVisorScene(scene) {
            #if STANDALONE
            // A Dock-click reopen can activate the hidden visor's live scene
            // instead of creating a main window, leaving nothing on screen.
            // Not during a summon (summonInFlight / visorShouldBeKey) and not
            // while the visor is showing — then it's a genuine stranded
            // reopen, so open a main window.
            if !isFirstActivation,
               !VisorSceneLifecycle.summonInFlight,
               !VisorWindowKeyOverride.visorShouldBeKey,
               !VisorController.shared.isVisible {
                Self.openMainWindowIfNoneConnected()
            }
            #endif
            return
        }

        if SettingsWindowController.shared.owns(scene) {
            SettingsWindowController.shared.sceneDidBecomeActive(windowScene)
            return
        }

        saveWindowGeometry(windowScene)
        // Reopened-window recovery (#279): let this scene's WindowAccessor
        // re-validate its claimed NSWindow now that the window is on screen,
        // and re-assert blur (per-NSWindow state, idempotent on both paths).
        NotificationCenter.default.post(name: .catalystSceneDidActivate, object: windowScene)
        Ghostty.App.shared?.applyWindowBlur()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene,
              !Self.isVisorScene(scene) else { return }
        // Capture geometry before the window loses focus (e.g. user moved it then switched apps).
        // Catalyst does not fire didUpdate on simple window moves, so this is the main hook
        // for catching origin changes during the app session.
        saveWindowGeometry(windowScene)
    }

    func windowScene(_ windowScene: UIWindowScene, didUpdate previousCoordinateSpace: UICoordinateSpace, interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation, traitCollection previousTraitCollection: UITraitCollection) {
        // Persist size/position changes for the active window. Initial geometry is set
        // up front in scene(_:willConnectTo:); didUpdate only handles ongoing changes.
        if Self.isVisorScene(windowScene) { return }
        if windowScene.activationState == .foregroundActive {
            saveWindowGeometry(windowScene)
        }
    }

    /// Size a genuinely new (Cmd-N) window to the last-focused window's geometry,
    /// cascading the origin when another window already exists. Restored windows
    /// do NOT come through here — they are sized by their own per-window saved
    /// frame in `MainView` (see the `hasPendingRestoration` gate in
    /// `scene(_:willConnectTo:)`). `WindowSizeManager` is the single store backing
    /// this "next new window" default.
    private func applyNewWindowCascadeGeometry(to windowScene: UIWindowScene) {
        let stored = WindowSizeManager.shared.frameForNewWindow()
        let currentFrame = windowScene.effectiveGeometry.systemFrame

        // For windows opened while the app is already running (additional scenes),
        // skip origin restore so they cascade rather than stack on the existing
        // window. The visor's scene must not count: it is invisible (or a
        // floating overlay), and treating it as "another window" made a
        // Dock-click reopen after a visor toggle lose the stored origin.
        let hasOtherWindow = UIApplication.shared.connectedScenes.contains { other in
            other !== windowScene && other is UIWindowScene && !Self.isAuxiliaryScene(other)
        }

        let origin: CGPoint
        if let storedOrigin = stored.origin, !hasOtherWindow,
           let visibleOrigin = Self.clampToVisibleScreen(origin: storedOrigin, size: stored.size, scene: windowScene) {
            origin = visibleOrigin
        } else {
            origin = currentFrame.origin
        }

        let newFrame = CGRect(origin: origin, size: stored.size)

        // Skip if it already matches what's on screen.
        if newFrame.equalTo(currentFrame) { return }

        logger.info("New window cascade geometry: \(newFrame.width)x\(newFrame.height) at (\(newFrame.origin.x), \(newFrame.origin.y))")
        let preferences = UIWindowScene.GeometryPreferences.Mac(systemFrame: newFrame)
        windowScene.requestGeometryUpdate(preferences) { error in
            logger.warning("requestGeometryUpdate error: \(error.localizedDescription)")
        }
    }

    /// Returns an origin that keeps the window mostly on a visible screen, or nil if no
    /// screen contains a meaningful portion of the proposed frame (e.g. a saved position
    /// from a now-disconnected display).
    static func clampToVisibleScreen(origin: CGPoint, size: CGSize, scene: UIWindowScene) -> CGPoint? {
        let proposed = CGRect(origin: origin, size: size)
        let screenBounds = scene.screen.bounds
        let intersection = proposed.intersection(screenBounds)
        let proposedArea = proposed.width * proposed.height
        guard proposedArea > 0 else { return nil }
        let coverage = (intersection.width * intersection.height) / proposedArea
        return coverage >= 0.5 ? origin : nil
    }

    private func saveWindowGeometry(_ windowScene: UIWindowScene) {
        // Settings keeps its own frame; a terminal window must not inherit it.
        if SettingsWindowController.shared.owns(windowScene) {
            SettingsWindowController.shared.saveFrame(of: windowScene)
            return
        }
        let frame = windowScene.effectiveGeometry.systemFrame
        guard frame.size.width >= Self.minWindowSize.width,
              frame.size.height >= Self.minWindowSize.height else { return }

        WindowSizeManager.shared.updateWindowFrame(frame)
    }
}

#endif
