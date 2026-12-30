//
//  DayNightThemeManager.swift
//  rootshell
//
//  Manages automatic theme switching based on system light/dark mode.
//

import Combine
import Foundation
import os
import UIKit

/// Manages automatic day/night theme switching based on system appearance
@MainActor
final class DayNightThemeManager: ObservableObject {
    static let shared = DayNightThemeManager()

    // MARK: - UserDefaults Keys

    private static let ownedKeys: Set<String> = [
        Settings.Theme.dayNightEnabled.name, Settings.Theme.dayNightDay.name, Settings.Theme.dayNightNight.name,
    ]

    /// True while `reload(keys:)` re-assigns properties from the store.
    private var isReloading = false

    // MARK: - Published Properties

    /// Whether day/night theme switching is enabled
    @Published var enabled: Bool {
        didSet {
            guard ProtectedDataGuard.isAvailable else { return }
            if !isReloading { SettingsStore.shared.set(Settings.Theme.dayNightEnabled, enabled) }
            handleEnabledChange(wasEnabled: oldValue)
        }
    }

    /// Theme to use during light mode
    @Published var dayTheme: String {
        didSet {
            guard ProtectedDataGuard.isAvailable else { return }
            if !isReloading { SettingsStore.shared.set(Settings.Theme.dayNightDay, dayTheme) }
            if enabled {
                applyCurrentTheme()
            }
        }
    }

    /// Theme to use during dark mode
    @Published var nightTheme: String {
        didSet {
            guard ProtectedDataGuard.isAvailable else { return }
            if !isReloading { SettingsStore.shared.set(Settings.Theme.dayNightNight, nightTheme) }
            if enabled {
                applyCurrentTheme()
            }
        }
    }

    /// Whether the system is currently in light mode
    @Published private(set) var isCurrentlyLight: Bool = true

    // MARK: - Private Properties

    /// Theme to revert to when feature is disabled
    private var defaultTheme: String

    /// Hidden UIView used to observe trait changes
    private var traitObserverView: TraitObserverView?

    /// Notification observer for scene activation (retry attaching observer)
    private var sceneActivationObserver: NSObjectProtocol?

    /// Notification observer for window becoming key (reliable window availability)
    private var windowBecameKeyObserver: NSObjectProtocol?

    /// Whether the initial theme has been applied with a real window
    private var hasAppliedInitialTheme = false

    /// Follows the in-app Appearance setting without waiting on the observer's trait pass
    private var appearanceModeTask: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.rootshell", category: "DayNightTheme")

    // MARK: - Initialization

    private init() {
        // Load saved settings
        let store = SettingsStore.shared
        self.enabled = store.get(Settings.Theme.dayNightEnabled)
        self.dayTheme = store.get(Settings.Theme.dayNightDay)
        self.nightTheme = store.get(Settings.Theme.dayNightNight)
        // deviceOnly restore point for the pre-day/night theme
        self.defaultTheme = store.get(Settings.Theme.dayNightDefault) ?? ThemeManager.shared.currentTheme

        SettingsRefreshHub.shared.register(keys: Self.ownedKeys) { [weak self] keys in
            self?.reload(keys: keys)
        }

        // Try to read current system appearance — may be unreliable before windows exist
        isCurrentlyLight = Self.currentInterfaceStyleIsLight()

        setupNotifications()

        if enabled {
            setupTraitObserver()
            applyCurrentTheme()
        }
    }

    // MARK: - Static Helpers

    /// Reads the current interface style, trying multiple sources for reliability.
    /// At app launch time, key window may not exist yet, so we also try the
    /// window scene's traitCollection directly.
    static func currentInterfaceStyleIsLight() -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let windowScene = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: isForeground) ?? scenes.first {
            // Try key window first (most reliable when available)
            if let keyWindow = windowScene.keyWindow {
                return keyWindow.traitCollection.userInterfaceStyle != .dark
            }
            // Try any window in the scene
            if let anyWindow = windowScene.windows.first {
                return anyWindow.traitCollection.userInterfaceStyle != .dark
            }
            // Try the scene's own trait collection
            let sceneStyle = windowScene.traitCollection.userInterfaceStyle
            if sceneStyle != .unspecified {
                return sceneStyle != .dark
            }
        }
        // Treat .unspecified as light (no window/scene available yet)
        return true
    }

    // MARK: - Private Methods

    private func setupNotifications() {
        // Handle the app or one of its windows coming or going. The activations also
        // cover a trait change that arrives while the state still reads .background.
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification,
                     UIScene.didActivateNotification, UIScene.didEnterBackgroundNotification] {
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let strongSelf = self else { return }
                Task { @MainActor in
                    strongSelf.syncWithInterfaceStyle()
                }
            }
        }

        // A newly key window replaces an observer whose window has closed
        NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let strongSelf = self else { return }
            Task { @MainActor in
                strongSelf.syncWithInterfaceStyle()
            }
        }

        // Closing the observed scene need not make any other window key
        NotificationCenter.default.addObserver(
            forName: UIScene.didDisconnectNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let strongSelf = self else { return }
            let scene = notification.object as? UIScene
            Task { @MainActor in
                strongSelf.syncWithInterfaceStyle(disconnecting: scene)
            }
        }

        appearanceModeTask = Task { @MainActor [weak self] in
            for await _ in AppearanceManager.shared.appearanceModeDidChange.values {
                self?.syncWithInterfaceStyle()
            }
        }
    }

    /// Re-reads owned keys after an external batch (iCloud, restore, config file).
    func reload(keys: Set<String>) {
        isReloading = true
        defer { isReloading = false }
        let store = SettingsStore.shared
        if keys.contains(Settings.Theme.dayNightDay.name) { dayTheme = store.get(Settings.Theme.dayNightDay) }
        if keys.contains(Settings.Theme.dayNightNight.name) { nightTheme = store.get(Settings.Theme.dayNightNight) }
        if keys.contains(Settings.Theme.dayNightEnabled.name) { enabled = store.get(Settings.Theme.dayNightEnabled) }
    }

    private func handleEnabledChange(wasEnabled: Bool) {
        if enabled && !wasEnabled {
            // Feature was just enabled — capture current theme for reversion
            defaultTheme = ThemeManager.shared.currentTheme
            SettingsStore.shared.set(Settings.Theme.dayNightDefault, defaultTheme)

            isCurrentlyLight = Self.currentInterfaceStyleIsLight()
            setupTraitObserver()
            applyCurrentTheme()
        } else if !enabled && wasEnabled {
            // Feature was just disabled
            teardownTraitObserver()

            // Revert to default theme
            Self.logger.info("Reverting to default theme: \(self.defaultTheme)")
            ThemeManager.shared.currentTheme = defaultTheme
        }
    }

    /// Re-check the system appearance and apply the correct theme if needed.
    /// Call this once the UI is fully loaded and the window exists, to fix
    /// any stale state from init() where no window was available.
    func recheckAppearance() {
        guard enabled else { return }

        let nowLight = Self.currentInterfaceStyleIsLight()
        if nowLight != isCurrentlyLight {
            Self.logger.info("recheckAppearance: correcting to \(nowLight ? "light" : "dark")")
            isCurrentlyLight = nowLight
        }
        // Force-apply even if isCurrentlyLight didn't change, because the
        // initial apply during init() may have fired before Ghostty.App
        // subscribed to themeDidChange.
        let theme = isCurrentlyLight ? dayTheme : nightTheme
        if ThemeManager.shared.currentTheme != theme {
            Self.logger.info("recheckAppearance: applying \(theme)")
            ThemeManager.shared.currentTheme = theme
        }
    }

    private func applyCurrentTheme() {
        guard enabled else { return }

        let theme = isCurrentlyLight ? dayTheme : nightTheme

        if ThemeManager.shared.currentTheme != theme {
            let mode = isCurrentlyLight ? "light" : "dark"
            Self.logger.info("Applying \(mode) theme: \(theme)")
            ThemeManager.shared.currentTheme = theme
        }
    }

    /// Re-reads the effective interface style (system or forced Appearance) and applies its theme.
    private func syncWithInterfaceStyle(disconnecting scene: UIScene? = nil) {
        guard enabled else { return }

        reattachOrphanedTraitObserver(disconnecting: scene)
        guard Self.hasForegroundScene(excluding: scene) else { return }

        let nowLight = Self.currentInterfaceStyleIsLight()
        if nowLight != isCurrentlyLight {
            Self.logger.info("Interface style is now \(nowLight ? "light" : "dark"), correcting")
            isCurrentlyLight = nowLight
            applyCurrentTheme()
        }
    }

    // MARK: - Trait Observer

    private func setupTraitObserver(excluding excludedScene: UIScene? = nil) {
        guard traitObserverView == nil else { return }

        if let window = Self.keyWindow(excluding: excludedScene) {
            attachTraitObserver(to: window)
        } else {
            // Window not ready yet — listen for both scene activation and window
            // becoming key. UIScene.didActivateNotification may fire before keyWindow
            // is set; UIWindow.didBecomeKeyNotification guarantees a usable window.
            sceneActivationObserver = NotificationCenter.default.addObserver(
                forName: UIScene.didActivateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let strongSelf = self else { return }
                Task { @MainActor in
                    strongSelf.retryTraitObserverAttachment()
                }
            }

            windowBecameKeyObserver = NotificationCenter.default.addObserver(
                forName: UIWindow.didBecomeKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let strongSelf = self else { return }
                // Delivered on .main; the hop below just re-enters MainActor.
                nonisolated(unsafe) let notification = notification
                Task { @MainActor in
                    strongSelf.handleWindowBecameKey(notification)
                }
            }
        }
    }

    private func handleWindowBecameKey(_ notification: Notification) {
        guard traitObserverView == nil, enabled else { return }

        // Use the window from the notification directly — guaranteed to be available
        if let window = notification.object as? UIWindow {
            attachTraitObserver(to: window)
            cleanupPendingObservers()
        }
    }

    private func retryTraitObserverAttachment() {
        guard traitObserverView == nil, enabled else { return }

        if let window = Self.keyWindow() {
            attachTraitObserver(to: window)
            cleanupPendingObservers()
        }
    }

    /// Remove one-shot observers used to wait for window availability
    private func cleanupPendingObservers() {
        if let observer = sceneActivationObserver {
            NotificationCenter.default.removeObserver(observer)
            sceneActivationObserver = nil
        }
        if let observer = windowBecameKeyObserver {
            NotificationCenter.default.removeObserver(observer)
            windowBecameKeyObserver = nil
        }
    }

    private func attachTraitObserver(to window: UIWindow) {
        let observer = TraitObserverView { [weak self] isLight in
            guard let self else { return }
            // Background flips are the system's light/dark snapshot passes, which one
            // window gets while another is in use. syncWithInterfaceStyle applies
            // the real change.
            guard let scene = self.traitObserverView?.window?.windowScene, Self.isForeground(scene) else { return }
            guard self.isCurrentlyLight != isLight else { return }
            Self.logger.info("System appearance changed to \(isLight ? "light" : "dark")")
            self.isCurrentlyLight = isLight
            self.applyCurrentTheme()
        }
        observer.isHidden = true
        observer.frame = .zero
        window.addSubview(observer)
        traitObserverView = observer

        // Now that we have a real window, re-check the actual interface style.
        // During init(), the window may not have existed yet, causing
        // isCurrentlyLight to default to true (light). Correct it now.
        let actuallyLight = window.traitCollection.userInterfaceStyle != .dark
        if actuallyLight != isCurrentlyLight,
           !hasAppliedInitialTheme || window.windowScene.map(Self.isForeground) == true {
            Self.logger.info("Correcting initial appearance to \(actuallyLight ? "light" : "dark")")
            isCurrentlyLight = actuallyLight
            if hasAppliedInitialTheme { applyCurrentTheme() }
        }
        // Always apply on first window attachment to ensure Ghostty surfaces
        // (which may have been created with a stale theme) get updated.
        // ThemeManager.currentTheme setter is idempotent if theme matches.
        if !hasAppliedInitialTheme {
            hasAppliedInitialTheme = true
            let theme = isCurrentlyLight ? dayTheme : nightTheme
            let mode = isCurrentlyLight ? "light" : "dark"
            Self.logger.info("Initial window theme apply: \(mode) → \(theme)")
            // Force-set even if ThemeManager already has this theme name,
            // because Ghostty.App may not have been subscribed when it was
            // first set during init().
            ThemeManager.shared.currentTheme = theme
            ThemeManager.shared.themeDidChange.send(theme)
        }
    }

    /// A closed window stops delivering trait changes to the observer inside it, and
    /// a background window's are ignored while another is in the foreground.
    private func reattachOrphanedTraitObserver(disconnecting disconnected: UIScene? = nil) {
        guard let observer = traitObserverView else { return }
        if let scene = observer.window?.windowScene, scene !== disconnected,
           Self.isForeground(scene)
            || (scene.activationState != .unattached && !Self.hasForegroundScene(excluding: disconnected)) { return }
        Self.logger.info("Trait observer's window closed or in the background, reattaching")
        teardownTraitObserver()
        setupTraitObserver(excluding: disconnected)
    }

    private func teardownTraitObserver() {
        traitObserverView?.removeFromSuperview()
        traitObserverView = nil
        cleanupPendingObservers()
    }

    /// Whether the scene's style is the real one. Mac Catalyst takes no app
    /// switcher snapshots, so any attached scene counts there.
    private static func isForeground(_ scene: UIScene) -> Bool {
        #if targetEnvironment(macCatalyst)
        scene.activationState != .unattached
        #else
        scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive
        #endif
    }

    private static func hasForegroundScene(excluding excludedScene: UIScene? = nil) -> Bool {
        UIApplication.shared.connectedScenes.contains {
            $0 is UIWindowScene && $0 !== excludedScene && isForeground($0)
        }
    }

    /// Key window of a foreground scene first; a disconnecting scene can still be listed.
    private static func keyWindow(excluding excludedScene: UIScene? = nil) -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0 !== excludedScene }
        let foreground = scenes.filter { $0.activationState == .foregroundActive }
        return (foreground + scenes.filter(isForeground) + scenes).lazy.compactMap(\.keyWindow).first
    }
}

// MARK: - TraitObserverView

/// Hidden UIView that observes system interface style changes via `registerForTraitChanges`.
private final class TraitObserverView: UIView {
    private let onChange: @MainActor (Bool) -> Void

    init(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: TraitObserverView, _: UITraitCollection) in
            let isLight = self.traitCollection.userInterfaceStyle != .dark
            self.onChange(isLight)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
