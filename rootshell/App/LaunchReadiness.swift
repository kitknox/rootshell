//
//  LaunchReadiness.swift
//  rootshell
//
//  A launch that starts before first unlock reads empty defaults. Nothing
//  that caches settings (the terminal runtime, its managers, scene content)
//  is built until the unlock work in AppDelegate has primed them.
//

import SwiftUI
import os
#if canImport(UIKit)
import UIKit
#endif

@MainActor @Observable
final class LaunchReadiness {
    static let shared = LaunchReadiness()

    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "LaunchReadiness")

    /// The process started while protected data was unavailable.
    let launchedLocked: Bool
    /// The process started while the app was backgrounded (e.g. `devicectl` launch while locked).
    /// Building scene views and `UIInputView`s before unlock binds Duo keyboard scenes to the wrong display.
    let launchedInBackground: Bool
    /// Shared terminal runtime; every `LaunchGate` opens once it exists.
    private(set) var ghosttyApp: Ghostty.App?
    /// True once protected data is available and `AppDelegate` has primed settings.
    private(set) var isSettingsReady = false
    @ObservationIgnored private var readyActions: [@MainActor () -> Void] = []
    @ObservationIgnored private var settingsReadyActions: [@MainActor () -> Void] = []
    @ObservationIgnored private var isOpening = false
    @ObservationIgnored private var needsManagerRefreshBeforeOpen = false
    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    var isReady: Bool { ghosttyApp != nil }

    private init() {
        launchedLocked = !ProtectedDataGuard.isAvailable
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        launchedInBackground = UIApplication.shared.applicationState == .background
        #else
        launchedInBackground = false
        #endif
        if launchedLocked {
            needsManagerRefreshBeforeOpen = true
            Self.logger.warning("Launched before protected data was available; holding scene content")
        } else if launchedInBackground {
            Self.logger.info("Launched in background while locked/inactive; holding scene content until active")
            installActivationObserverIfNeeded()
        } else {
            open()
        }
    }

    func whenSettingsReady(_ action: @escaping @MainActor () -> Void) {
        if isSettingsReady {
            action()
        } else {
            settingsReadyActions.append(action)
        }
    }

    func waitUntilSettingsReady() async {
        if isSettingsReady { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            whenSettingsReady { continuation.resume() }
        }
    }

    func whenReady(_ action: @escaping @MainActor () -> Void) {
        if isReady {
            action()
        } else {
            readyActions.append(action)
        }
    }

    func waitUntilReady() async {
        if isReady { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            whenReady { continuation.resume() }
        }
    }

    /// Called by `AppDelegate` once protected data is available and settings are primed.
    func markReady() {
        if !isSettingsReady {
            isSettingsReady = true
            let actions = settingsReadyActions
            settingsReadyActions = []
            for action in actions {
                action()
            }
        }
        attemptOpenIfReady()
    }

    private func attemptOpenIfReady() {
        guard isSettingsReady, !isReady else { return }
        guard ProtectedDataGuard.isAvailable else {
            needsManagerRefreshBeforeOpen = true
            ProtectedDataGuard.whenAvailable {
                LaunchReadiness.shared.attemptOpenIfReady()
            }
            return
        }
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        // `activationObserver` can run ahead of `AppDelegate`'s observer in the same
        // `didBecomeActive` broadcast, so `isSecureDrawProhibitedAtomic` is checked
        // on the next turn inside `scheduleOpenAfterUnlockIfNeeded()`.
        guard UIApplication.shared.applicationState == .active else {
            installActivationObserverIfNeeded()
            return
        }
        #endif
        scheduleOpenAfterUnlockIfNeeded()
    }

    private func installActivationObserverIfNeeded() {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let observer = self.activationObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self.activationObserver = nil
                }
                self.attemptOpenIfReady()
            }
        }
        #endif
    }

    private func scheduleOpenAfterUnlockIfNeeded() {
        guard !isReady, !isOpening else { return }
        isOpening = true
        Task { @MainActor in
            // Let any active FrontBoard foreground/unlock transaction finish before
            // building the scene hierarchy and acquiring first responder.
            var attempts = 0
            while ForegroundActivationGate.shared.isUnsafeForSceneMutation, attempts < 50 {
                attempts += 1
                try? await Task.sleep(for: .milliseconds(20))
            }
            self.isOpening = false
            guard !self.isReady else { return }
            guard ProtectedDataGuard.isAvailable else {
                self.needsManagerRefreshBeforeOpen = true
                Self.logger.info("Protected data became unavailable before launch gate opened; rearming wait")
                ProtectedDataGuard.whenAvailable {
                    LaunchReadiness.shared.attemptOpenIfReady()
                }
                return
            }
            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            guard UIApplication.shared.applicationState == .active,
                  !Ghostty.isSecureDrawProhibitedAtomic else {
                Self.logger.info("App left active state before launch gate opened; rearming activation wait")
                self.installActivationObserverIfNeeded()
                return
            }
            #endif
            if self.needsManagerRefreshBeforeOpen {
                self.needsManagerRefreshBeforeOpen = false
                BackupImporter.refreshAllManagers()
            }
            open()
            Self.logger.info("Launch ready after activation")
        }
    }

    private func open() {
        guard ghosttyApp == nil else { return }
        // Register the selected font before Ghostty surfaces use it (catalog loads on a worker).
        _ = FontManager.shared
        // Its notification observer must exist before any MainView posts.
        _ = RemoteSessionTracker.shared
        #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        _ = LiveActivityManager.shared
        #endif
        // Applies the correct theme on launch and starts observing appearance.
        _ = DayNightThemeManager.shared
        ghosttyApp = Ghostty.App()
        let actions = readyActions
        readyActions = []
        for action in actions {
            action()
        }
    }
}

/// Shows scene content only once the launch is ready.
struct LaunchGate<Content: View>: View {
    @ViewBuilder let content: (Ghostty.App) -> Content

    var body: some View {
        if let app = LaunchReadiness.shared.ghosttyApp {
            content(app)
        } else {
            // Settings are unreadable here; match the system launch screen.
            Color(uiColor: .systemBackground).ignoresSafeArea()
        }
    }
}

/// Keeps `AppearanceManager` from being created before the launch is ready.
/// The mode reaches views only through its window trait override: a root
/// `preferredColorScheme` is copied into each sheet as it presents and never
/// updated, so an open sheet kept the previous mode.
struct AppearanceColorSchemeModifier: ViewModifier {
    private let appearance = AppearanceManager.shared

    func body(content: Content) -> some View {
        content
    }
}
