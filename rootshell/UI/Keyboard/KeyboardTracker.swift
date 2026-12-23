//
//  KeyboardTracker.swift
//  rootshell
//
//  Tracks keyboard state to detect hardware vs software keyboard
//  Uses GCKeyboard API (iOS 14+) for reliable hardware keyboard detection
//

import UIKit
import GameController
import os

@Observable
class KeyboardTracker {
    @MainActor
    static let shared = KeyboardTracker()

    // MARK: - Public Properties

    /// True if running as iPad app on macOS (always has hardware keyboard)
    @MainActor
    private(set) var isMacOSCompatibilityMode: Bool = {
        if #available(iOS 14.0, *) {
            return ProcessInfo.processInfo.isiOSAppOnMac
        }
        return false
    }()

    /// True if a hardware keyboard is attached, false if using on-screen keyboard
    @MainActor
    private(set) var isHardwareKeyboard: Bool = false

    /// Physical hardware modifiers currently held. Kept here because
    /// `GCKeyboardInput` has a single change handler shared by the whole app.
    @MainActor
    private(set) var hardwareModifierFlags: UIKeyModifierFlags = []

    /// True if the on-screen (software) keyboard is currently visible
    @MainActor
    private(set) var isSoftwareKeyboardVisible: Bool = false

    /// Current keyboard frame
    @MainActor
    private(set) var keyboardFrame: CGRect = .zero

    /// Keyboard notifications are process-wide. Capture the actual input
    /// owner's window when its controller is queried rather than choosing an
    /// arbitrary connected scene. Keep it through hide/overlay transitions.
    @MainActor @ObservationIgnored
    private(set) weak var inputOwnerWindow: UIWindow?

    @MainActor
    func setInputOwnerWindow(_ window: UIWindow?) {
        guard let window else { return }
        inputOwnerWindow = window
    }

    /// True while UIKit has any input view on screen, including a toolbar-only
    /// or accessory-only layout below the software-keyboard threshold. Those
    /// layouts hide and re-show through the same keyboard notifications and
    /// safe-area shuffle as a full keyboard, so the preservation latches must
    /// cover them too.
    @MainActor
    var isAnyInputViewPresented: Bool {
        isSoftwareKeyboardVisible || visibleKeyboardHeight(for: keyboardFrame) > 0
    }

    /// Set when a latch armed for a sub-threshold layout. Any visible frame
    /// then counts as the layout returning, so the re-shown toolbar is not
    /// mistaken for a still-hidden keyboard and committed away on release.
    @MainActor private var overlayPreservationCoversInputViewOnly = false

    @MainActor
    private func isPreservedLayoutFrameVisible(_ frame: CGRect, inputViewOnly: Bool) -> Bool {
        if inputViewOnly { return visibleKeyboardHeight(for: frame) > 0 }
        return isSoftwareKeyboardFrameVisible(frame)
    }

    /// True while the keyboard show/hide animation is in progress
    @MainActor
    private(set) var isKeyboardAnimating: Bool = false

    /// True from willShow/willHide until the layout driven by the keyboard's
    /// end frame has settled. Terminal resizes wait only this long, so the
    /// grid reaches its final size while the keyboard is still moving.
    @MainActor @ObservationIgnored
    private(set) var isHoldingResizesForKeyboard: Bool = false

    /// When the keyboard's end frame last changed or its layout settled.
    @MainActor @ObservationIgnored
    private var keyboardGeometryChangedAt: ContinuousClock.Instant? {
        didSet { keyboardGeometryGeneration &+= 1 }
    }

    /// Counts keyboard geometry changes, so a consumer can act once per change.
    @MainActor @ObservationIgnored
    private(set) var keyboardGeometryGeneration: UInt64 = 0

    /// A layout change this soon after a keyboard change is the keyboard's
    /// own discrete step, not a live drag, and needs no size debounce.
    @MainActor
    var keyboardGeometryChangedRecently: Bool {
        guard let changedAt = keyboardGeometryChangedAt else { return false }
        return changedAt.duration(to: .now) < .milliseconds(300)
    }

    /// True while iOS is hiding the software keyboard as part of an app
    /// inactive/background transition. During this window, consumers should
    /// keep the last visible keyboard layout instead of treating the keyboard
    /// as user-dismissed.
    @MainActor
    private(set) var isPreservingSoftwareKeyboardForAppTransition: Bool = false

    /// True while an overlay (tab switcher, sheet, connection sidebar) owns the
    /// keyboard and the terminal's resign is hiding the software keyboard.
    /// During this window, consumers keep the last visible keyboard layout so
    /// the terminal's bounds never change across the overlay round trip; the
    /// hide is committed only if the keyboard doesn't return after release.
    @MainActor
    private(set) var isPreservingSoftwareKeyboardForOverlay: Bool = false

    /// True while an overlay in `window` has taken the keys off screen and only
    /// their layout is held, so nothing covers what is drawn beneath them.
    @MainActor
    func isKeyboardHiddenByOverlay(in window: UIWindow?) -> Bool {
        ignoredHiddenKeyboardFrameDuringOverlayPreservation && isPreservingKeyboardForOverlay(in: window)
    }

    /// Consumers that freeze layout on preserved keyboard state check this OR
    /// of both preservation latches (app transition + overlay).
    @MainActor
    var isPreservingSoftwareKeyboardLayout: Bool {
        isPreservingSoftwareKeyboardForAppTransition || isPreservingSoftwareKeyboardForOverlay
    }

    /// A released latch still owes its last frame for a moment; until then
    /// `keyboardFrame` can be the pre-transition one.
    @MainActor
    var isAppTransitionKeyboardCommitPending: Bool { appTransitionKeyboardCommitTask != nil }

    /// Window-scoped read of the overlay latch: true only while the latch is
    /// armed AND the given window is the preservation owner's window (or
    /// ownership was never window-resolved). Keeps one window's overlay from
    /// suppressing another window's resizes — rotating window B while window
    /// A has an overlay open must update B's grid immediately.
    @MainActor
    func isPreservingKeyboardForOverlay(in window: UIWindow?) -> Bool {
        guard isPreservingSoftwareKeyboardForOverlay else { return false }
        guard overlayOwnerWindowWasCaptured,
              let ownerWindow = overlayKeyboardPreservationOwnerWindow else {
            return true
        }
        guard let window else { return false }
        return window === ownerWindow
    }

    /// Stream factory for hardware keyboard state changes (supports multiple subscribers)
    /// Immediately yields current state on subscription, then yields on changes
    @MainActor
    func hardwareKeyboardStateDidChangeStream() -> AsyncStream<Bool> {
        let currentState = isHardwareKeyboard
        return AsyncStream { continuation in
            // Immediately yield current state so new subscribers don't miss it
            continuation.yield(currentState)

            let id = UUID()
            self.hardwareKeyboardStateContinuations[id] = continuation
            continuation.onTermination = { _ in
                Task { @MainActor in
                    KeyboardTracker.shared.hardwareKeyboardStateContinuations[id] = nil
                }
            }
        }
    }

    /// Stream factory for physical modifier changes (supports multiple subscribers).
    /// Immediately yields the current snapshot, then yields on transitions.
    @MainActor
    func hardwareModifierStateDidChangeStream() -> AsyncStream<UIKeyModifierFlags> {
        refreshHardwareModifierState()
        let currentState = hardwareModifierFlags
        return AsyncStream { continuation in
            continuation.yield(currentState)

            let id = UUID()
            self.hardwareModifierStateContinuations[id] = continuation
            continuation.onTermination = { _ in
                Task { @MainActor in
                    KeyboardTracker.shared.hardwareModifierStateContinuations[id] = nil
                }
            }
        }
    }

    /// Stream factory for software keyboard visibility changes (supports multiple subscribers)
    /// Immediately yields current state on subscription, then yields on changes
    @MainActor
    func softwareKeyboardVisibilityDidChangeStream() -> AsyncStream<Bool> {
        let currentState = isSoftwareKeyboardVisible
        return AsyncStream { continuation in
            // Immediately yield current state so new subscribers don't miss it
            continuation.yield(currentState)

            let id = UUID()
            self.softwareKeyboardVisibilityContinuations[id] = continuation
            continuation.onTermination = { _ in
                Task { @MainActor in
                    KeyboardTracker.shared.softwareKeyboardVisibilityContinuations[id] = nil
                }
            }
        }
    }

    /// Stream factory for keyboard animation state changes (supports multiple subscribers)
    /// Immediately yields current state on subscription, then yields on changes
    @MainActor
    func keyboardAnimationDidChangeStream() -> AsyncStream<Bool> {
        let currentState = isKeyboardAnimating
        return AsyncStream { continuation in
            continuation.yield(currentState)

            let id = UUID()
            self.keyboardAnimationContinuations[id] = continuation
            continuation.onTermination = { _ in
                Task { @MainActor in
                    KeyboardTracker.shared.keyboardAnimationContinuations[id] = nil
                }
            }
        }
    }

    // MARK: - Private Properties

    private var isTrackingKeyboard = false

    @MainActor
    private var hardwareKeyboardStateContinuations: [UUID: AsyncStream<Bool>.Continuation] = [:]

    @MainActor
    private var hardwareModifierStateContinuations: [UUID: AsyncStream<UIKeyModifierFlags>.Continuation] = [:]

    @MainActor
    private var pressedHardwareModifierKeys: Set<GCKeyCode> = []

    // Only actual key-down callbacks populate this set, never a GC snapshot.
    // It survives terminal focus handoffs, but not scene/app deactivation.
    @MainActor
    private var shortcutRecoveryModifierKeys: Set<GCKeyCode> = []

    @MainActor
    var shortcutRecoverySides: Set<UIKeyboardHIDUsage> {
        Set(shortcutRecoveryModifierKeys.compactMap { UIKeyboardHIDUsage(rawValue: Int($0.rawValue)) })
    }

    @MainActor
    var shortcutRecoveryModifierFlags: UIKeyModifierFlags {
        Self.modifierFlags(for: shortcutRecoveryModifierKeys)
    }

    @MainActor
    private var softwareKeyboardVisibilityContinuations: [UUID: AsyncStream<Bool>.Continuation] = [:]

    @MainActor
    private var keyboardAnimationContinuations: [UUID: AsyncStream<Bool>.Continuation] = [:]

    /// Safety timer to auto-clear isKeyboardAnimating if the didShow/didHide notification
    /// is never delivered (e.g., app lifecycle transition mid-animation, focus loss).
    @MainActor
    private var keyboardAnimationSafetyTimer: Timer?

    @MainActor @ObservationIgnored
    private var keyboardResizeHoldTask: Task<Void, Never>?

    /// Long enough for the paired willChangeFrame/willShow posts and the
    /// SwiftUI padding pass they drive to coalesce into one resize.
    private static let keyboardResizeHoldDuration: Duration = .milliseconds(50)

    @MainActor
    private var appTransitionKeyboardPreservationTask: Task<Void, Never>?

    @MainActor
    private var ignoredHiddenKeyboardFrameDuringPreservation = false

    /// Last visible frame the active scene (or a rotated window) reported
    /// while the app-transition latch held.
    @MainActor
    private var appTransitionReturnedKeyboardFrame: CGRect?

    /// An uncommitted frame from the previous trip. A hide, an active or
    /// rotated frame, or a hardware-confirmed frame from this trip outranks it.
    @MainActor
    private var appTransitionCarriedKeyboardFrame: CGRect?

    /// Frames posted before the app is active are restoration noise (the
    /// accessory detaches and reattaches); only a later one shows where the
    /// keyboard settled.
    @MainActor
    private var appTransitionKeyboardReturnedWhileActive = false

    /// The input window's size the held keyboard frame belongs to.
    @MainActor
    private var appTransitionWindowSize: CGSize?

    /// The window rotated during this trip.
    @MainActor
    private var appTransitionWindowWasResized = false

    /// The pending hide came from an uncommitted previous trip.
    @MainActor
    private var appTransitionHideIsCarried = false

    /// Latest visible frame from the inactive scene. Untrusted on its own;
    /// used only when the hardware keyboard changed during the trip.
    @MainActor
    private var appTransitionInactiveKeyboardFrame: CGRect?

    @MainActor
    private var appTransitionHardwareKeyboardAtArm = false

    @MainActor
    private var overlayKeyboardPreservationReleaseTask: Task<Void, Never>?

    @MainActor
    private var ignoredHiddenKeyboardFrameDuringOverlayPreservation = false

    /// Height threshold to treat a keyboard frame as an on-screen keyboard
    static let softwareKeyboardHeightThreshold: CGFloat = 120
    private static let appTransitionKeyboardPreservationDuration: Duration = .milliseconds(750)
    /// Quiet time after the returned keyboard's last frame before the latch
    /// releases. Covers the with/without-accessory flaps on the way back.
    private static let appTransitionKeyboardSettleDuration: Duration = .milliseconds(150)
    /// How long a fresh frame from UIKit gets to supersede the latched one.
    private static let appTransitionKeyboardCommitDelay: Duration = .milliseconds(100)
    /// visionOS keyboard frames below this height are a hardware keyboard's bar.
    private static let visionOSHardwareKeyboardMaxHeight: CGFloat = 100

    @MainActor
    private var appTransitionKeyboardCommitTask: Task<Void, Never>?

    /// The frame (or `.zero` for a hide) the pending commit will apply.
    @MainActor
    private var appTransitionPendingCommitFrame: CGRect?

    /// True when the physical Cmd+Period system-cancel chord is down right now.
    /// Pure GCKeyboard poll used only to disambiguate an event that already
    /// arrived (translated Escape, or Period with Command stripped); it never
    /// initiates dispatch, so a stale latched Command bit cannot inject input
    /// on its own. Requiring Escape to NOT be down rejects a real Escape press
    /// even under a stale Command latch.
    @MainActor
    static func isSystemCancelChordPhysicallyDown() -> Bool {
        #if os(visionOS)
        return false
        #else
        guard UIApplication.shared.applicationState == .active,
              let input = GCKeyboard.coalesced?.keyboardInput,
              input.button(forKeyCode: .period)?.isPressed == true,
              input.button(forKeyCode: .escape)?.isPressed != true else { return false }
        let commandDown = input.button(forKeyCode: .leftGUI)?.isPressed == true
            || input.button(forKeyCode: .rightGUI)?.isPressed == true
        let extraModifier = [GCKeyCode.leftShift, .rightShift, .leftControl,
                             .rightControl, .leftAlt, .rightAlt]
            .contains { input.button(forKeyCode: $0)?.isPressed == true }
        return commandDown && !extraModifier
        #endif
    }

    // MARK: - Initialization

    private init() {
        // On macOS, always start with hardware keyboard detected
        if isMacOSCompatibilityMode {
            isHardwareKeyboard = true
        } else {
            // Check initial hardware keyboard state using GCKeyboard API
            #if !os(visionOS)
            isHardwareKeyboard = GCKeyboard.coalesced != nil
            Ghostty.logger.debug("KeyboardTracker: Initial GCKeyboard state - isHardware=\(self.isHardwareKeyboard)")
            #endif
        }
        startTracking()

        // Set up keyboard input handler if keyboard is already connected
        #if !os(visionOS)
        if GCKeyboard.coalesced != nil {
            setupKeyboardInputHandler()
        }
        #endif
    }

    deinit {
        // Remove observers synchronously (allowed from deinit)
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Public Methods

    @MainActor
    func startTracking() {
        guard !isTrackingKeyboard else { return }
        isTrackingKeyboard = true

        // GCKeyboard notifications for hardware keyboard connect/disconnect (most reliable)
        #if !os(visionOS)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hardwareKeyboardDidConnect(_:)),
            name: .GCKeyboardDidConnect,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hardwareKeyboardDidDisconnect(_:)),
            name: .GCKeyboardDidDisconnect,
            object: nil
        )
        #endif

        // On Mac Catalyst, reinstall keyboard handler when app becomes active
        // The GCKeyboard instance can change during sleep/wake cycles without
        // firing connect/disconnect notifications
        #if targetEnvironment(macCatalyst)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive(_:)),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        #endif

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillResignActiveForKeyboard(_:)),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sceneWillDeactivateForKeyboard(_:)),
            name: UIScene.willDeactivateNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sceneDidActivateForKeyboard(_:)),
            name: UIScene.didActivateNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActiveForKeyboard(_:)),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )

        // Keyboard frame notifications (for tracking keyboard frame, secondary detection)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillShow(_:)),
            name: UIResponder.keyboardWillShowNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardDidChangeFrame(_:)),
            name: UIResponder.keyboardDidChangeFrameNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardDidShow(_:)),
            name: UIResponder.keyboardDidShowNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardDidHide(_:)),
            name: UIResponder.keyboardDidHideNotification,
            object: nil
        )
    }

    @MainActor
    func stopTracking() {
        guard isTrackingKeyboard else { return }
        isTrackingKeyboard = false
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - GCKeyboard Handlers (Primary Detection)

    @MainActor
    @objc private func hardwareKeyboardDidConnect(_ notification: Notification) {
        Ghostty.logger.debug("KeyboardTracker: GCKeyboard connected")
        updateHardwareKeyboardState(true)
        setupKeyboardInputHandler()
    }

    @MainActor
    @objc private func hardwareKeyboardDidDisconnect(_ notification: Notification) {
        Ghostty.logger.debug("KeyboardTracker: GCKeyboard disconnected")
        resetHardwareModifierState()
        updateHardwareKeyboardState(false)
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    @objc private func appDidBecomeActive(_ notification: Notification) {
        // On Mac Catalyst, the GCKeyboard instance can change during sleep/wake
        // or other system events without firing connect/disconnect notifications.
        // Reinstall the handler to ensure Ctrl+key handling continues to work.
        if GCKeyboard.coalesced != nil {
            Ghostty.logger.debug("KeyboardTracker: App became active, reinstalling keyboard handler")
            setupKeyboardInputHandler()
        }
    }
    #endif

    @MainActor
    @objc private func appWillResignActiveForKeyboard(_ notification: Notification) {
        // Reserved system shortcuts can swallow key-up. Never carry a held
        // modifier snapshot or a running key repeat across an app activation boundary.
        resetHardwareModifierState()
        stopTrackedKeyRepeat()
        beginAppTransitionKeyboardPreservationIfNeeded(autoClearIfAppStaysActive: false)
    }

    @MainActor
    @objc private func sceneWillDeactivateForKeyboard(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              scene === inputOwnerWindow?.windowScene else { return }
        shortcutRecoveryModifierKeys.removeAll()
        TerminalKeyRepeatManager.clearOneShots()
        stopTrackedKeyRepeat()
        beginAppTransitionKeyboardPreservationIfNeeded(autoClearIfAppStaysActive: true)
    }

    @MainActor
    private func beginAppTransitionKeyboardPreservationIfNeeded(autoClearIfAppStaysActive: Bool) {
        guard isAnyInputViewPresented || isPreservingSoftwareKeyboardForAppTransition else { return }
        appTransitionKeyboardPreservationTask?.cancel()
        appTransitionKeyboardPreservationTask = nil
        // Scene deactivation and app resignation both land here; a re-arm
        // keeps what this trip already recorded.
        if !isPreservingSoftwareKeyboardForAppTransition {
            // An uncommitted result from the last trip may be the only record
            // of it (UIKit won't re-report a hide), so it seeds this cycle.
            let carried = appTransitionPendingCommitFrame
            cancelAppTransitionKeyboardCommit()
            isPreservingSoftwareKeyboardForAppTransition = true
            ignoredHiddenKeyboardFrameDuringPreservation = carried == .zero
            appTransitionHideIsCarried = carried == .zero
            appTransitionReturnedKeyboardFrame = nil
            appTransitionCarriedKeyboardFrame = carried == .zero ? nil : carried
            appTransitionKeyboardReturnedWhileActive = false
            appTransitionWindowSize = inputOwnerWindow?.bounds.size
            appTransitionWindowWasResized = false
            appTransitionInactiveKeyboardFrame = nil
            appTransitionHardwareKeyboardAtArm = hardwareKeyboardAttachedNow
        }
        setKeyboardAnimating(false)

        if autoClearIfAppStaysActive {
            appTransitionKeyboardPreservationTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.appTransitionKeyboardPreservationDuration)
                guard let self, !Task.isCancelled else { return }
                guard UIApplication.shared.applicationState == .active else { return }
                self.clearAppTransitionKeyboardPreservation()
            }
        }
    }

    @MainActor
    @objc private func sceneDidActivateForKeyboard(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              scene === inputOwnerWindow?.windowScene else { return }
        scheduleAppTransitionKeyboardPreservationClear()
    }

    @MainActor
    @objc private func appDidBecomeActiveForKeyboard(_ notification: Notification) {
        refreshHardwareModifierState()
        scheduleAppTransitionKeyboardPreservationClear()
    }

    /// Once the keyboard is back in the active app, release after a short
    /// quiet period (each new frame restarts it); otherwise wait the full
    /// window for it.
    @MainActor
    private func scheduleAppTransitionKeyboardPreservationClear() {
        guard isPreservingSoftwareKeyboardForAppTransition else { return }
        let delay = appTransitionKeyboardReturnedWhileActive
            ? Self.appTransitionKeyboardSettleDuration
            : Self.appTransitionKeyboardPreservationDuration
        appTransitionKeyboardPreservationTask?.cancel()
        appTransitionKeyboardPreservationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.clearAppTransitionKeyboardPreservation()
        }
    }

    /// The last latched frame can be stale: the release lets focus state apply
    /// and UIKit then posts the keyboard's real frame. Apply the latched frame
    /// (or hide) only if nothing newer arrives first.
    @MainActor
    private func scheduleAppTransitionKeyboardCommit(_ frame: CGRect) {
        appTransitionKeyboardCommitTask?.cancel()
        appTransitionPendingCommitFrame = frame
        appTransitionKeyboardCommitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.appTransitionKeyboardCommitDelay)
            guard let self, !Task.isCancelled else { return }
            self.appTransitionKeyboardCommitTask = nil
            self.appTransitionPendingCommitFrame = nil
            let overlayHolds = self.isPreservingSoftwareKeyboardForOverlay
            if frame == .zero {
                // An overlay opened meanwhile owns the hide commit.
                if overlayHolds {
                    self.ignoredHiddenKeyboardFrameDuringOverlayPreservation = true
                    return
                }
                self.keyboardFrame = .zero
                self.updateSoftwareKeyboardVisibility(false)
                EffectManager.shared.clearPreservedKeyboardLayout()
                // Applies the zero frame too, which recomputes docking.
                EffectManager.shared.resyncKeyboardFrameAfterPreservation()
            } else {
                self.applyKeyboardFrameEnd(frame)
                if !overlayHolds { EffectManager.shared.resyncKeyboardFrameAfterPreservation() }
            }
        }
    }

    /// A newer frame from UIKit supersedes the pending commit.
    @MainActor
    private func cancelAppTransitionKeyboardCommit() {
        appTransitionKeyboardCommitTask?.cancel()
        appTransitionKeyboardCommitTask = nil
        appTransitionPendingCommitFrame = nil
    }

    @MainActor
    private func clearAppTransitionKeyboardPreservation() {
        var pendingCommit: CGRect?
        // A hardware keyboard came or went while away, and only the inactive
        // scene saw the result (say, toolbar only): newer, real evidence that
        // outranks anything carried from an earlier trip.
        let hardwareFrame = appTransitionReturnedKeyboardFrame == nil
            ? appTransitionInactiveKeyboardFrame.flatMap { hardwareKeyboardChanged(for: $0) ? $0 : nil }
            : nil
        if let hardwareFrame {
            if hardwareFrame != keyboardFrame { pendingCommit = hardwareFrame }
        } else if ignoredHiddenKeyboardFrameDuringPreservation {
            if isPreservingSoftwareKeyboardForOverlay {
                // While an overlay latch is also up, the overlay release owns
                // the eventual hide commit — committing here would collapse
                // the frozen layout under the still-open overlay. Transfer
                // the pending hide instead of dropping it.
                ignoredHiddenKeyboardFrameDuringOverlayPreservation = true
            } else {
                pendingCommit = .zero
            }
        } else if let returnedFrame = appTransitionReturnedKeyboardFrame {
            if returnedFrame != keyboardFrame { pendingCommit = returnedFrame }
        } else if let carriedFrame = appTransitionCarriedKeyboardFrame,
                  carriedFrame != keyboardFrame {
            pendingCommit = carriedFrame
        }
        if let pendingCommit { scheduleAppTransitionKeyboardCommit(pendingCommit) }
        isPreservingSoftwareKeyboardForAppTransition = false
        ignoredHiddenKeyboardFrameDuringPreservation = false
        appTransitionReturnedKeyboardFrame = nil
        appTransitionKeyboardReturnedWhileActive = false
        appTransitionWindowSize = nil
        appTransitionWindowWasResized = false
        appTransitionHideIsCarried = false
        appTransitionInactiveKeyboardFrame = nil
        appTransitionCarriedKeyboardFrame = nil
        appTransitionKeyboardPreservationTask?.cancel()
        appTransitionKeyboardPreservationTask = nil
        // With a commit pending, the tracker still holds the pre-trip frame,
        // which measures wrong against a rotated window. The commit, or the
        // fresh frame that supersedes it, resyncs instead.
        if pendingCommit == nil, !isPreservingSoftwareKeyboardForOverlay {
            EffectManager.shared.resyncKeyboardFrameAfterPreservation()
        }
    }

    // MARK: - Overlay Keyboard Preservation

    /// The single current owner of the overlay latch — the window whose
    /// overlay-driven resign is hiding the keyboard. Single and latest-wins,
    /// not reference-counted: the keyboard is one process-wide resource, so
    /// only the window that currently holds it can meaningfully freeze its
    /// layout. Weak so a window destroyed with its overlay open cannot pin
    /// the latch. Set ONLY when the latch actually arms — an overlay that
    /// never armed preservation holds no claim and can't block release.
    @MainActor
    private weak var overlayKeyboardPreservationOwner: AnyObject?

    /// The owner's window, passed explicitly at arm time. A hide that
    /// arrives while a DIFFERENT window has focus is a real user action in
    /// that window and must not be swallowed.
    @MainActor
    private weak var overlayKeyboardPreservationOwnerWindow: UIWindow?

    @MainActor
    private var overlayOwnerWindowWasCaptured = false

    /// Arm the overlay preservation latch before an overlay-driven first
    /// responder resign hides the software keyboard. Idempotent; no-op when
    /// no input view is up (nothing to preserve). Toolbar-only and
    /// accessory-only layouts arm it too: the terminal's toolbar-reserve latch
    /// keeps the padding, but only this latch drops the size and bottom-inset
    /// pushes from the safe-area shuffle. A begin from a second window while
    /// armed transfers ownership to it (latest wins). The caller passes its
    /// own window — never derived from isKeyWindow scans, which are
    /// unreliable on iPadOS multi-window (see WindowSceneReporter).
    @MainActor
    func beginOverlayKeyboardPreservation(owner: AnyObject, window: UIWindow?) {
        // Cancel any pending release first: a reopen inside the settle window
        // must keep the latch armed, including when the guards below return.
        overlayKeyboardPreservationReleaseTask?.cancel()
        overlayKeyboardPreservationReleaseTask = nil
        if isPreservingSoftwareKeyboardForOverlay {
            overlayKeyboardPreservationOwner = owner
            overlayKeyboardPreservationOwnerWindow = window
            overlayOwnerWindowWasCaptured = window != nil
            return
        }
        guard isAnyInputViewPresented else { return }
        overlayPreservationCoversInputViewOnly = !isSoftwareKeyboardVisible
        isPreservingSoftwareKeyboardForOverlay = true
        ignoredHiddenKeyboardFrameDuringOverlayPreservation = false
        overlayKeyboardPreservationOwner = owner
        overlayKeyboardPreservationOwnerWindow = window
        overlayOwnerWindowWasCaptured = window != nil
    }

    /// Release this owner's claim on the overlay latch. A no-op unless the
    /// caller is the current owner, so a window closing an overlay that never
    /// armed (or whose claim another window has since taken over) can't
    /// unfreeze someone else's layout. Also called from window/scene cleanup
    /// so teardown releases deterministically instead of waiting for the next
    /// keyboard event to notice the dead owner.
    @MainActor
    func endOverlayKeyboardPreservation(owner: AnyObject) {
        guard isPreservingSoftwareKeyboardForOverlay,
              overlayKeyboardPreservationOwner === owner else { return }
        scheduleOverlayKeyboardPreservationRelease()
    }

    /// Schedule the settle-window release. The latch stays up for the settle
    /// window so the terminal's keyboard re-show (which carries fresh
    /// geometry — orientation, keyboard type) lands while still preserved;
    /// if the keyboard never returns (hardware keyboard attached, restore
    /// failed), the pending hide is committed — or handed to the
    /// app-transition latch when one is active — so layout catches up with
    /// one legitimate resize.
    @MainActor
    private func scheduleOverlayKeyboardPreservationRelease() {
        guard isPreservingSoftwareKeyboardForOverlay else { return }
        overlayKeyboardPreservationReleaseTask?.cancel()
        overlayKeyboardPreservationReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.appTransitionKeyboardPreservationDuration)
            guard let self, !Task.isCancelled else { return }
            guard self.isPreservingSoftwareKeyboardForOverlay else { return }
            if self.ignoredHiddenKeyboardFrameDuringOverlayPreservation {
                if self.isPreservingSoftwareKeyboardForAppTransition {
                    // Symmetric with clearAppTransitionKeyboardPreservation's
                    // deferral: hand the pending hide to the app-transition
                    // latch instead of resizing layout while inactive.
                    self.noteAppTransitionHide()
                } else {
                    self.keyboardFrame = .zero
                    self.updateSoftwareKeyboardVisibility(false)
                    EffectManager.shared.clearPreservedKeyboardLayout()
                }
            }
            self.releaseOverlayKeyboardPreservationNow()
        }
    }

    /// Drop the latch immediately without committing anything. Used when the
    /// hide being processed is a real user action (foreign-window hide) — the
    /// normal notification flow then updates state — and as the final step of
    /// the scheduled release.
    @MainActor
    private func releaseOverlayKeyboardPreservationNow() {
        isPreservingSoftwareKeyboardForOverlay = false
        overlayPreservationCoversInputViewOnly = false
        ignoredHiddenKeyboardFrameDuringOverlayPreservation = false
        overlayKeyboardPreservationOwner = nil
        overlayKeyboardPreservationOwnerWindow = nil
        overlayOwnerWindowWasCaptured = false
        overlayKeyboardPreservationReleaseTask?.cancel()
        overlayKeyboardPreservationReleaseTask = nil
        EffectManager.shared.resyncKeyboardFrameAfterPreservation()
        // Terminals drop size pushes while the latch is armed (the container
        // safe-area shuffle when the keyboard physically hides/reshows wobbles
        // their bounds by the home-indicator inset). UIKit never re-fires a
        // dropped layout, so tell them to flush; an unchanged size dedupes to
        // nothing at the framebuffer cache.
        NotificationCenter.default.post(name: .overlayKeyboardPreservationEnded, object: nil)
    }

    /// Whether keyboard events still belong to the latch's owner window,
    /// judged by the activeAppearance trait — the established focus signal
    /// on iOS/iPadOS (isKeyWindow is unreliable with multi-window; see
    /// WindowSceneReporter.currentWindowIsKey). True when ownership was
    /// never window-resolved (bias toward preserving); false when the
    /// owner's window died or another window took focus.
    @MainActor
    private var overlayKeyboardPreservationOwnerWindowIsActive: Bool {
        guard overlayOwnerWindowWasCaptured else { return true }
        // Owner window deallocated: nothing left to preserve for.
        guard let window = overlayKeyboardPreservationOwnerWindow else { return false }
        // == .active matches the repo's authoritative focus checks
        // (WindowSceneReporter.currentWindowIsKey); .unspecified must NOT
        // count as active or a foreign window's hide stays swallowed during
        // attachment/scene transitions.
        if window.traitCollection.activeAppearance == .active { return true }
        // Asymmetric on purpose: `.active` on the owner keeps preserving, but
        // its ABSENCE does not stop it. Both `.inactive` and `.unspecified`
        // occur transiently while the iPhone tab sidebar is reparented onto
        // this same window and takes first responder, and releasing there drops
        // the latch mid-open — one bounce in each direction. Require positive
        // evidence that another window took focus. That also subsumes the old
        // isAppOrSceneTransitioningAway case: during an app/scene transition no
        // foreign window is active, so this still preserves.
        return !foreignWindowHoldsFocus(besides: window)
    }

    /// Whether a window other than the latch owner's holds focus. Other scenes
    /// only: same-scene system windows (remote keyboard, text effects) report
    /// `.active` and would be false positives. Uses `activeAppearance`, never
    /// `isKeyWindow` — see WindowSceneReporter.currentWindowIsKey. Always false
    /// on single-window iPhone.
    @MainActor
    private func foreignWindowHoldsFocus(besides ownerWindow: UIWindow) -> Bool {
        guard let ownerScene = ownerWindow.windowScene else { return false }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene,
                  windowScene !== ownerScene,
                  windowScene.activationState == .foregroundActive else { continue }
            for window in windowScene.windows
            where window.windowLevel == .normal
                && !window.isHidden
                && window.rootViewController != nil {
                if window.traitCollection.activeAppearance == .active { return true }
            }
        }
        return false
    }

    /// Notification-time read of the overlay latch that also detects an owner
    /// that died without calling end (a window destroyed with its overlay
    /// open) and starts the release path for it.
    @MainActor
    private func overlayKeyboardPreservationIsActive() -> Bool {
        if isPreservingSoftwareKeyboardForOverlay,
           overlayKeyboardPreservationReleaseTask == nil,
           overlayKeyboardPreservationOwner == nil {
            scheduleOverlayKeyboardPreservationRelease()
        }
        return isPreservingSoftwareKeyboardForOverlay
    }

    // MARK: - GCKeyboard Input Handler for CTRL+Arrow

    /// Key repeat state for GCKeyboard-routed keys.
    @MainActor
    private var trackedRepeatTimer: Timer?
    @MainActor
    private var trackedRepeatKeyCode: GCKeyCode?
    @MainActor
    private var trackedRepeatValidator: (() -> Bool)?
    @MainActor
    private var trackedRepeatAction: (() -> Void)?

    @MainActor
    private func setupKeyboardInputHandler() {
        #if !os(visionOS)
        guard let keyboard = GCKeyboard.coalesced,
              let keyboardInput = keyboard.keyboardInput else {
            Ghostty.logger.debug("KeyboardTracker: No keyboard input available")
            return
        }

        refreshHardwareModifierState()

        keyboardInput.keyChangedHandler = { [weak self] _, key, keyCode, pressed in
            if !pressed {
                TerminalKeyRepeatManager.notePhysicalRelease(keyCode)
            }

            // Detect modifier key changes to refresh link detection
            // (e.g., Cmd+hover should highlight links without requiring mouse movement)
            let isModifierKey = keyCode == .leftGUI || keyCode == .rightGUI ||
                                keyCode == .leftControl || keyCode == .rightControl ||
                                keyCode == .leftShift || keyCode == .rightShift ||
                                keyCode == .leftAlt || keyCode == .rightAlt
            if isModifierKey {
                // The main dispatch queue preserves edge order. Independent
                // MainActor tasks may execute a rapid press/release out of
                // order and leave the shared modifier snapshot latched.
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.notifyModifierKeyChange(keyCode: keyCode, pressed: pressed)
                    }
                }
                return
            }

            // Never trust the GC button snapshot for modifiers: it latches a
            // key-up that landed while the app was inactive (#417).
            guard let input = GCKeyboard.coalesced?.keyboardInput else { return }
            let held = Self.livePhysicalModifierFlags(input: input)
            let ctrlHeld = held.contains(.control)

            // Check if this is an arrow key
            let isArrowKey = keyCode == .upArrow || keyCode == .downArrow ||
                             keyCode == .leftArrow || keyCode == .rightArrow

            // On Mac Catalyst, Option+printable keys don't fire pressesBegan.
            // Handle them here via GCKeyboard so Ghostty's encoder produces
            // correct sequences. Only catch printable keys — Tab, Escape, F-keys,
            // Return, and arrows have dedicated UIKeyCommand handlers.
            #if targetEnvironment(macCatalyst)
            let altHeld = held.contains(.alternate)
            // ⌘⌥ chords are app shortcuts (UIKeyCommand / keybinds via
            // pressesBegan, which does fire with Command held); forwarding them
            // here would also type Alt+key into whatever terminal is focused.
            let cmdHeld = held.contains(.command)

            let isSpecialKey = isArrowKey
                || keyCode == .tab || keyCode == .escape || keyCode == .returnOrEnter
                || keyCode == .deleteOrBackspace || keyCode == .deleteForward
                || keyCode == .home || keyCode == .end
                || keyCode == .pageUp || keyCode == .pageDown
                || (keyCode.rawValue >= GCKeyCode.F1.rawValue
                    && keyCode.rawValue <= GCKeyCode.F12.rawValue)

            if altHeld && !cmdHeld && !isSpecialKey {
                // Keep printable edges ordered with the modifier edges above.
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        if pressed {
                            self?.handleModifierPrintableKeyDown(keyCode, hardwareModifiers: held)
                        } else {
                            self?.handleTrackedPrintableKeyUp(keyCode)
                        }
                    }
                }
                return
            }

            if !pressed {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.handleTrackedPrintableKeyUp(keyCode)
                    }
                }
            }
            #endif

            // Only handle Ctrl+Arrow keys here
            // Ctrl+A-Z are handled via UIKeyCommand on Mac Catalyst for proper multi-window routing
            guard isArrowKey else { return }

            guard ctrlHeld else {
                // Control released - stop any repeat
                Task { @MainActor in
                    self?.stopTrackedKeyRepeat()
                }
                return
            }

            if pressed {
                Task { @MainActor in
                    self?.handleCtrlArrowDown(keyCode)
                }
            } else {
                Task { @MainActor in
                    self?.stopTrackedKeyRepeat(matching: keyCode)
                }
            }
        }
        #endif
    }

    @MainActor
    private func handleCtrlArrowDown(_ keyCode: GCKeyCode) {
        guard UIApplication.shared.applicationState == .active,
              let terminalView = focusedTerminalView(),
              !terminalView.shouldYieldHardwareInputToEmojiUI else { return }
        #if !os(visionOS)
        if ModTapManager.shared.swapsCommandOption,
           Self.livePhysicalModifierFlags(input: GCKeyboard.coalesced?.keyboardInput).contains(.alternate) { return }
        #endif
        sendCtrlArrowSequence(keyCode, to: terminalView)

        // Repeat only while the arrow and Control stay down and the terminal
        // that received the press keeps focus, so repeats can't cross panes.
        startTrackedKeyRepeat(for: keyCode, validator: { [weak terminalView] in
            #if !os(visionOS)
            guard let terminalView, terminalView.isFirstResponder,
                  !terminalView.shouldYieldHardwareInputToEmojiUI,
                  let input = GCKeyboard.coalesced?.keyboardInput,
                  input.button(forKeyCode: keyCode)?.isPressed == true else {
                return false
            }
            return Self.livePhysicalModifierFlags(input: input).contains(.control)
            #else
            return false
            #endif
        }, action: { [weak self, weak terminalView] in
            guard let terminalView else { return }
            self?.sendCtrlArrowSequence(keyCode, to: terminalView)
        })
    }

    @MainActor
    private func startTrackedKeyRepeat(
        for keyCode: GCKeyCode,
        validator: @escaping () -> Bool,
        action: @escaping () -> Void
    ) {
        stopTrackedKeyRepeat()
        let timing = KeyRepeatTiming.hardware
        guard timing.isEnabled else { return }
        trackedRepeatKeyCode = keyCode
        trackedRepeatValidator = validator
        trackedRepeatAction = action

        let delay = timing.delay
        let interval = timing.interval

        let delayTimer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self, self.trackedRepeatKeyCode == keyCode else { return }
                guard self.trackedRepeatValidator?() != false else {
                    self.stopTrackedKeyRepeat(matching: keyCode)
                    return
                }

                let repeatTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self = self, self.trackedRepeatKeyCode == keyCode else { return }
                        guard self.trackedRepeatValidator?() != false else {
                            self.stopTrackedKeyRepeat(matching: keyCode)
                            return
                        }
                        self.trackedRepeatAction?()
                    }
                }
                RunLoop.main.add(repeatTimer, forMode: .common)
                self.trackedRepeatTimer = repeatTimer
                self.trackedRepeatAction?()
            }
        }
        RunLoop.main.add(delayTimer, forMode: .common)
        trackedRepeatTimer = delayTimer
    }

    @MainActor
    private func stopTrackedKeyRepeat(matching keyCode: GCKeyCode? = nil) {
        guard keyCode == nil || trackedRepeatKeyCode == keyCode else { return }
        trackedRepeatTimer?.invalidate()
        trackedRepeatTimer = nil
        trackedRepeatKeyCode = nil
        trackedRepeatValidator = nil
        trackedRepeatAction = nil
    }

    #if targetEnvironment(macCatalyst)
    /// Handle Option-based printable key chords on Mac Catalyst via GCKeyboard.
    /// pressesBegan doesn't fire for Option+printable on Catalyst, so this is
    /// the only path that can route through Ghostty's encoder for layout-correct encoding.
    @MainActor
    private func handleModifierPrintableKeyDown(
        _ keyCode: GCKeyCode,
        hardwareModifiers: UIKeyModifierFlags
    ) {
        guard UIApplication.shared.applicationState == .active,
              let terminalView = focusedTerminalView(),
              !terminalView.shouldYieldHardwareInputToEmojiUI else { return }
        stopTrackedKeyRepeat()
        // With the swap enabled physical Option belongs to the Command
        // shortcut path. Physical Command uses the raw press repeat owner.
        guard !ModTapManager.shared.swapsCommandOption else {
            terminalView.didHandleOptionKey = true
            return
        }
        // Only the newest printable chord owns repeat/text suppression. An
        // older control-action key may still be physically down during rollover.
        terminalView.inputController.controlCharacterPresses.removeAll()

        // GCKeyCode raw values match UIKeyboardHIDUsage raw values (both are USB HID)
        guard let hidUsage = UIKeyboardHIDUsage(rawValue: Int(keyCode.rawValue)) else { return }

        let heldModifierKeys = Set(pressedHardwareModifierKeys.compactMap {
            UIKeyboardHIDUsage(rawValue: Int($0.rawValue))
        })
        guard let chord = terminalView.catalystModifierPrintableChord(
            hidUsage: hidUsage, hardwareModifiers: hardwareModifiers, heldModifierKeys: heldModifierKeys
        ) else { return }
        let keyModifiers = chord.modifiers

        let sent = terminalView.sendCatalystModifierPrintableChord(
            chord, hidUsage: hidUsage, action: .press
        )

        guard sent else { return }
        terminalView.didHandleOptionKey = true
        if let byte = chord.controlCharacter {
            terminalView.inputController.controlCharacterPresses[hidUsage] = byte
        } else {
            terminalView.specialKeyPressModifiers[hidUsage] = keyModifiers
        }

        startTrackedKeyRepeat(for: keyCode, validator: { [weak terminalView] in
            guard let terminalView, terminalView.isFirstResponder,
                  UIApplication.shared.applicationState == .active,
                  !terminalView.shouldYieldHardwareInputToEmojiUI,
                  let input = GCKeyboard.coalesced?.keyboardInput,
                  input.button(forKeyCode: keyCode)?.isPressed == true else { return false }
            if let byte = chord.controlCharacter {
                guard terminalView.inputController.controlCharacterPresses[hidUsage] == byte else { return false }
            } else {
                guard terminalView.specialKeyPressModifiers[hidUsage] == keyModifiers else { return false }
            }

            let held = Self.livePhysicalModifierFlags(input: input)
            return held.isSuperset(of: hardwareModifiers)
        }, action: { [weak terminalView] in
            guard let terminalView else { return }
            _ = terminalView.sendCatalystModifierPrintableChord(
                chord, hidUsage: hidUsage, action: .repeat
            )
        })
    }

    /// Send release event for any tracked printable key handled through Ghostty.
    @MainActor
    private func handleTrackedPrintableKeyUp(_ keyCode: GCKeyCode) {
        stopTrackedKeyRepeat(matching: keyCode)

        guard let terminalView = focusedTerminalView() else { return }
        guard let hidUsage = UIKeyboardHIDUsage(rawValue: Int(keyCode.rawValue)) else { return }

        terminalView.inputController.controlCharacterPresses.removeValue(forKey: hidUsage)
        if let pressModifiers = terminalView.specialKeyPressModifiers.removeValue(forKey: hidUsage) {
            terminalView.sendKeyViaGhostty(
                keyCode: hidUsage, action: .release, modifiers: pressModifiers
            )
        }
    }
    #endif

    @MainActor
    private func sendCtrlArrowSequence(_ keyCode: GCKeyCode, to terminalView: Ghostty.TerminalView) {
        // Map GCKeyCode to direction character
        let directionCode: Character
        switch keyCode {
        case .upArrow: directionCode = "A"
        case .downArrow: directionCode = "B"
        case .rightArrow: directionCode = "C"
        case .leftArrow: directionCode = "D"
        default: return
        }

        // Check for additional modifiers
        var modifierParam = 5 // Base CTRL
        #if !os(visionOS)
        let held = Self.livePhysicalModifierFlags(input: GCKeyboard.coalesced?.keyboardInput)
        if held.contains(.shift) { modifierParam += 1 }
        if ModTapManager.shared.logicalFlags(held).contains(.alternate) { modifierParam += 2 }
        #endif

        // Send CSI 1;{modifier}{direction} sequence
        let sequence = "\u{1B}[1;\(modifierParam)\(directionCode)"

        if let data = sequence.data(using: .utf8) {
            terminalView.sendUserInput(data)
        }
    }

    @MainActor
    private func notifyModifierKeyChange(keyCode: GCKeyCode, pressed: Bool) {
        updateHardwareModifierState(keyCode: keyCode, pressed: pressed)

        guard let terminalView = focusedTerminalView() else { return }
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        terminalView.keyRepeatManager.modifiersChanged(Self.livePhysicalModifierFlags(input: GCKeyboard.coalesced?.keyboardInput))
        #endif
        terminalView.handleModifierKeyChange(keyCode: keyCode, pressed: pressed)
    }

    /// Hardware input is process-wide. Search for its first responder across
    /// scenes; this is routing a physical event, not measuring UI geometry.
    @MainActor
    private func focusedTerminalView() -> Ghostty.TerminalView? {
        guard let keyWindow = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }) else { return nil }
        return findTerminalView(in: keyWindow)
    }

    /// Sample at hover entry and presentation, even when a key transition
    /// happened before this window started observing the keyboard.
    @MainActor
    static var previewModifierFlags: UIKeyModifierFlags {
        #if targetEnvironment(macCatalyst) || os(visionOS)
        return livePhysicalModifierFlags(input: nil)
        #else
        return livePhysicalModifierFlags(input: GCKeyboard.coalesced?.keyboardInput)
        #endif
    }

    /// Modifiers physically held right now. GCKeyboard's snapshot latches a
    /// modifier whose key-up landed while the app was inactive, so Catalyst
    /// reads the session-wide event flags instead.
    private nonisolated static func livePhysicalModifierFlags(input: GCKeyboardInput?) -> UIKeyModifierFlags {
        #if targetEnvironment(macCatalyst)
        guard let flags = CGEvent(source: nil)?.flags else { return [] }
        var modifiers: UIKeyModifierFlags = []
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskAlternate) { modifiers.insert(.alternate) }
        if flags.contains(.maskAlphaShift) { modifiers.insert(.alphaShift) }
        return modifiers
        #elseif os(visionOS)
        return []
        #else
        guard let input else { return [] }
        let keys = modifierKeyCodes.filter { input.button(forKeyCode: $0)?.isPressed == true }
        return modifierFlags(for: Set(keys))
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// UIKeyCommand flags describe a binding, so toggle state must be read
    /// from the live event flags rather than from the command declaration.
    nonisolated static var isCapsLockActive: Bool {
        livePhysicalModifierFlags(input: nil).contains(.alphaShift)
    }
    #endif

    @MainActor
    private func updateHardwareModifierState(keyCode: GCKeyCode, pressed: Bool) {
        guard Self.isModifierKey(keyCode) else { return }
        if pressed, UIApplication.shared.applicationState == .active {
            shortcutRecoveryModifierKeys.insert(keyCode)
        } else {
            shortcutRecoveryModifierKeys.remove(keyCode)
        }
        if pressed {
            pressedHardwareModifierKeys.insert(keyCode)
        } else {
            pressedHardwareModifierKeys.remove(keyCode)
        }
        setHardwareModifierFlags(Self.modifierFlags(for: pressedHardwareModifierKeys))
    }

    @MainActor
    private func refreshHardwareModifierState() {
        #if os(visionOS)
        resetHardwareModifierState()
        #else
        guard let input = GCKeyboard.coalesced?.keyboardInput else {
            resetHardwareModifierState()
            return
        }
        let keys = Self.modifierKeyCodes.filter {
            input.button(forKeyCode: $0)?.isPressed == true
        }
        pressedHardwareModifierKeys = Set(keys)
        setHardwareModifierFlags(Self.modifierFlags(for: pressedHardwareModifierKeys))
        #endif
    }

    @MainActor
    private func resetHardwareModifierState() {
        TerminalKeyRepeatManager.clearOneShots()
        shortcutRecoveryModifierKeys.removeAll()
        pressedHardwareModifierKeys.removeAll()
        setHardwareModifierFlags([])
    }

    @MainActor
    private func setHardwareModifierFlags(_ flags: UIKeyModifierFlags) {
        guard hardwareModifierFlags != flags else { return }
        hardwareModifierFlags = flags
        for continuation in hardwareModifierStateContinuations.values {
            continuation.yield(flags)
        }
    }

    private nonisolated static let modifierKeyCodes: [GCKeyCode] = [
        .leftGUI, .rightGUI, .leftControl, .rightControl,
        .leftShift, .rightShift, .leftAlt, .rightAlt,
    ]

    private static func isModifierKey(_ keyCode: GCKeyCode) -> Bool {
        modifierKeyCodes.contains(keyCode)
    }

    private nonisolated static func modifierFlags(for keys: Set<GCKeyCode>) -> UIKeyModifierFlags {
        var flags: UIKeyModifierFlags = []
        if keys.contains(.leftGUI) || keys.contains(.rightGUI) { flags.insert(.command) }
        if keys.contains(.leftControl) || keys.contains(.rightControl) { flags.insert(.control) }
        if keys.contains(.leftShift) || keys.contains(.rightShift) { flags.insert(.shift) }
        if keys.contains(.leftAlt) || keys.contains(.rightAlt) { flags.insert(.alternate) }
        return flags
    }

    @MainActor
    private func findTerminalView(in view: UIView) -> Ghostty.TerminalView? {
        if let terminalView = view as? Ghostty.TerminalView, terminalView.isFirstResponder {
            return terminalView
        }
        for subview in view.subviews {
            if let found = findTerminalView(in: subview) {
                return found
            }
        }
        return nil
    }

    @MainActor
    private func updateHardwareKeyboardState(_ newState: Bool) {
        // On macOS, always use hardware keyboard
        if isMacOSCompatibilityMode {
            return
        }

        let wasHardwareKeyboard = isHardwareKeyboard
        isHardwareKeyboard = newState

        if wasHardwareKeyboard != isHardwareKeyboard {
            Ghostty.logger.debug("KeyboardTracker: Hardware keyboard state changed to \(self.isHardwareKeyboard)")
            notifyHardwareKeyboardStateChanged(isHardwareKeyboard)
        }
    }

    @MainActor
    private func notifyHardwareKeyboardStateChanged(_ state: Bool) {
        for continuation in hardwareKeyboardStateContinuations.values {
            continuation.yield(state)
        }
    }

    @MainActor
    private func updateSoftwareKeyboardVisibility(_ isVisible: Bool) {
        let wasVisible = isSoftwareKeyboardVisible
        isSoftwareKeyboardVisible = isVisible

        if wasVisible != isSoftwareKeyboardVisible {
            let visible = isSoftwareKeyboardVisible
            Ghostty.logger.debug("KeyboardTracker: Software keyboard visibility changed to \(visible)")
            for continuation in softwareKeyboardVisibilityContinuations.values {
                continuation.yield(isSoftwareKeyboardVisible)
            }
        }
    }

    @MainActor
    private func setKeyboardAnimating(_ animating: Bool) {
        guard isKeyboardAnimating != animating else { return }
        isKeyboardAnimating = animating

        keyboardAnimationSafetyTimer?.invalidate()
        keyboardAnimationSafetyTimer = nil

        if animating {
            // Safety net: auto-clear after 1s in case didShow/didHide is never delivered
            // (app backgrounding mid-animation, focus loss, interrupted transition).
            // Keyboard animations are typically ~250ms, so 1s is very generous.
            keyboardAnimationSafetyTimer = Timer.scheduledTimer(
                withTimeInterval: 1.0,
                repeats: false
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setKeyboardAnimating(false)
                }
            }
        }

        // The animation-end consumers flush on their own.
        if !animating { endKeyboardResizeHold(notify: false) }

        for continuation in keyboardAnimationContinuations.values {
            continuation.yield(animating)
        }
    }

    @MainActor
    private func beginKeyboardResizeHold() {
        isHoldingResizesForKeyboard = true
        keyboardResizeHoldTask?.cancel()
        keyboardResizeHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.keyboardResizeHoldDuration)
            guard !Task.isCancelled else { return }
            self?.endKeyboardResizeHold(notify: true)
        }
    }

    @MainActor
    private func endKeyboardResizeHold(notify: Bool) {
        keyboardResizeHoldTask?.cancel()
        keyboardResizeHoldTask = nil
        guard isHoldingResizesForKeyboard else { return }
        isHoldingResizesForKeyboard = false
        guard notify else { return }
        keyboardGeometryChangedAt = .now
        NotificationCenter.default.post(name: .keyboardLayoutDidSettle, object: nil)
    }

    // MARK: - UIKeyboard Notification Handlers (Frame Tracking)

    @MainActor
    @objc private func keyboardWillShow(_ notification: Notification) {
        // A show absorbed by the app-transition latch moves nothing on screen.
        guard updateKeyboardFrame(from: notification) else { return }
        setKeyboardAnimating(true)
        // Every accepted will-notification restarts the hold, even mid-animation.
        beginKeyboardResizeHold()
    }

    @MainActor
    @objc private func keyboardWillHide(_ notification: Notification) {
        guard !shouldPreserveKeyboardStateForOverlay(notification) else {
            setKeyboardAnimating(false)
            return
        }
        guard !shouldPreserveKeyboardStateForAppTransition(notification) else {
            setKeyboardAnimating(false)
            return
        }
        guard updateKeyboardFrame(from: notification) else { return }
        setKeyboardAnimating(true)
        beginKeyboardResizeHold()
    }

    @MainActor
    @objc private func keyboardDidShow(_ notification: Notification) {
        setKeyboardAnimating(false)
    }

    @MainActor
    @objc private func keyboardDidHide(_ notification: Notification) {
        guard !shouldPreserveKeyboardStateForOverlay(notification) else {
            setKeyboardAnimating(false)
            return
        }
        guard !shouldPreserveKeyboardStateForAppTransition(notification) else { return }
        setKeyboardAnimating(false)
    }

    /// Overlay-latch bookkeeping only, so a dismissal the OS signals as a bare
    /// will/didChangeFrame pair is recognized at will time instead of one
    /// animation later. Symmetric, so the re-show edge can't lag either.
    /// Deliberately never assigns `keyboardFrame` or touches
    /// `setKeyboardAnimating` — willChangeFrame repeats during an interactive
    /// drag with no guaranteed terminator, and sizeDidChange bails while
    /// animating. Inert when the matching willHide/willShow does arrive: same
    /// runloop turn, and every branch here is idempotent.
    @MainActor
    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        // UIKit can move the keyboard with no willShow/willHide, and
        // EffectManager adopts this frame now; the stale commit must not
        // land on top of it before didChangeFrame arrives.
        if !isPreservingSoftwareKeyboardForAppTransition {
            cancelAppTransitionKeyboardCommit()
        } else if let end = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
            // Latched: record the destination and restart the settle, so a
            // release between will and did can't commit the older frame.
            if recordAppTransitionKeyboardFrame(end) { beginKeyboardResizeHold() }
        }
        guard isPreservingSoftwareKeyboardForOverlay else { return }
        guard let keyboardFrameEnd =
                notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        guard overlayKeyboardPreservationOwnerWindowIsActive else {
            // Same as the willHide and didChangeFrame paths: keyboard activity
            // in a foreign focused window is real. Releasing here rather than
            // returning matters because EffectManager gates on the latch when
            // it applies frames, and its visibility-stream consumer only bumps
            // keyboardStateVersion — it never clears keyboardFrame/height. A
            // latch left armed through this notification would have it discard
            // the hidden frame and keep the terminal padded for a vanished
            // keyboard.
            releaseOverlayKeyboardPreservationNow()
            return
        }
        if isPreservedLayoutFrameVisible(keyboardFrameEnd, inputViewOnly: overlayPreservationCoversInputViewOnly) {
            // Mirrors updateKeyboardFrame's visible-frame branch: refresh the
            // latched geometry without ending the latch. Release stays with the
            // other handlers so this one has no release path of its own.
            ignoredHiddenKeyboardFrameDuringOverlayPreservation = false
        } else {
            _ = shouldPreserveKeyboardStateForOverlay(notification)
        }
    }

    @MainActor
    @objc private func keyboardDidChangeFrame(_ notification: Notification) {
        _ = updateKeyboardFrame(from: notification)
    }

    /// Returns false when the frame was held back rather than applied.
    @MainActor
    private func updateKeyboardFrame(from notification: Notification) -> Bool {
        guard let userInfo = notification.userInfo,
              let keyboardFrameEnd = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return false
        }

        if overlayKeyboardPreservationIsActive() {
            if overlayKeyboardPreservationOwnerWindowIsActive {
                guard isPreservedLayoutFrameVisible(keyboardFrameEnd, inputViewOnly: overlayPreservationCoversInputViewOnly) else {
                    ignoredHiddenKeyboardFrameDuringOverlayPreservation = true
                    return false
                }
                // A visible frame (close-side re-show, rotation, a sheet's own
                // keyboard) refreshes the latched geometry without clearing the
                // latch — the overlay presence, not a frame event, ends it.
                ignoredHiddenKeyboardFrameDuringOverlayPreservation = false
            } else {
                // Keyboard activity in a foreign focused window is real —
                // drop the freeze and process the frame normally.
                releaseOverlayKeyboardPreservationNow()
            }
        }

        if isPreservingSoftwareKeyboardForAppTransition {
            return recordAppTransitionKeyboardFrame(keyboardFrameEnd)
        }

        cancelAppTransitionKeyboardCommit()
        applyKeyboardFrameEnd(keyboardFrameEnd)
        return true
    }

    /// iOS hides, re-shows and flaps the keyboard across the round trip. Hold
    /// every frame; the release applies only the last, so a keyboard that
    /// comes back where it was moves nothing. True when it applied (rotation).
    @MainActor
    @discardableResult
    private func recordAppTransitionKeyboardFrame(_ keyboardFrameEnd: CGRect) -> Bool {
        let isActive = inputSceneIsActive
        var applied = false
        // Any on-screen input view counts, so a keyboard that comes back as a
        // toolbar is kept rather than committed as a hide.
        if visibleKeyboardHeight(for: keyboardFrameEnd) > 0 {
            // A resized window (rotation) means the held frame no longer fits
            // the layout: apply this one now. Snapshot re-layouts keep the
            // window's size, so their frames stay held.
            if let size = inputOwnerWindow?.bounds.size,
               let heldSize = appTransitionWindowSize, size != heldSize {
                appTransitionWindowSize = size
                appTransitionWindowWasResized = true
                applyKeyboardFrameEnd(keyboardFrameEnd)
                EffectManager.shared.resyncKeyboardFrameAfterPreservation()
                applied = true
            }
            // A hide carried from the last trip stands until the active app
            // shows the keyboard; an inactive snapshot is no evidence.
            if isActive || !appTransitionHideIsCarried {
                ignoredHiddenKeyboardFrameDuringPreservation = false
                appTransitionHideIsCarried = false
            }
            // Inactive frames are snapshot or restoration states, except after
            // a rotation, where they are the new geometry settling.
            if isActive || appTransitionWindowWasResized {
                appTransitionReturnedKeyboardFrame = keyboardFrameEnd
                if isActive { appTransitionKeyboardReturnedWhileActive = true }
            } else {
                appTransitionInactiveKeyboardFrame = keyboardFrameEnd
            }
        } else {
            noteAppTransitionHide()
            Ghostty.logger.debug("KeyboardTracker: Ignored transient app-transition keyboard frame")
        }
        if isActive { scheduleAppTransitionKeyboardPreservationClear() }
        return applied
    }

    /// Every app-transition hide goes through here, so a newer hide always
    /// drops the older frames it supersedes. A carried hide stays carried:
    /// only the active scene showing the keyboard ends it.
    @MainActor
    private func noteAppTransitionHide() {
        ignoredHiddenKeyboardFrameDuringPreservation = true
        appTransitionReturnedKeyboardFrame = nil
        appTransitionInactiveKeyboardFrame = nil
        appTransitionKeyboardReturnedWhileActive = false
    }

    @MainActor
    private func applyKeyboardFrameEnd(_ keyboardFrameEnd: CGRect) {
        if keyboardFrame != keyboardFrameEnd { keyboardGeometryChangedAt = .now }
        keyboardFrame = keyboardFrameEnd
        let visibleHeight = visibleKeyboardHeight(for: keyboardFrameEnd)
        updateSoftwareKeyboardVisibility(visibleHeight > Self.softwareKeyboardHeightThreshold)

        // On macOS, always use hardware keyboard (no on-screen keyboard available)
        if isMacOSCompatibilityMode {
            Ghostty.logger.debug("KeyboardTracker: Running on macOS, always using hardware keyboard")
            return
        }

        // On visionOS, use height-based detection as fallback since GCKeyboard may not be available
        #if os(visionOS)
        let wasHardwareKeyboard = isHardwareKeyboard
        // Use height-based detection: software keyboards are tall (200-350pt)
        // Hardware keyboard accessory bars are small (< 100pt)
        isHardwareKeyboard = keyboardFrameEnd.height < Self.visionOSHardwareKeyboardMaxHeight

        if wasHardwareKeyboard != isHardwareKeyboard {
            Ghostty.logger.debug("KeyboardTracker: visionOS height-based detection - isHardware=\(self.isHardwareKeyboard)")
            notifyHardwareKeyboardStateChanged(isHardwareKeyboard)
        }
        #else
        // On iOS/iPadOS, GCKeyboard handles detection - we just track the frame here
        // Double-check GCKeyboard state in case notifications were missed
        let gcKeyboardConnected = GCKeyboard.coalesced != nil
        if gcKeyboardConnected != isHardwareKeyboard {
            Ghostty.logger.debug("KeyboardTracker: GCKeyboard state sync - was \(self.isHardwareKeyboard), now \(gcKeyboardConnected)")
            updateHardwareKeyboardState(gcKeyboardConnected)
            // Reinstall key handler if keyboard reconnected - the old handler was on a different instance
            if gcKeyboardConnected {
                setupKeyboardInputHandler()
            }
        }
        #endif

        Ghostty.logger.debug("KeyboardTracker: Frame updated, height=\(keyboardFrameEnd.height), isHardware=\(self.isHardwareKeyboard)")
    }

    @MainActor
    private func shouldPreserveKeyboardStateForOverlay(_ notification: Notification) -> Bool {
        guard overlayKeyboardPreservationIsActive() else { return false }
        guard overlayKeyboardPreservationOwnerWindowIsActive else {
            // A hide while another window has focus is that window's user
            // dismissing its keyboard — release the freeze (its preserved
            // layout is already gone) and let the hide process normally.
            releaseOverlayKeyboardPreservationNow()
            return false
        }
        guard let userInfo = notification.userInfo,
              let keyboardFrameEnd = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            ignoredHiddenKeyboardFrameDuringOverlayPreservation = true
            return true
        }
        let shouldPreserve = !isPreservedLayoutFrameVisible(keyboardFrameEnd, inputViewOnly: overlayPreservationCoversInputViewOnly)
        if shouldPreserve {
            ignoredHiddenKeyboardFrameDuringOverlayPreservation = true
        }
        return shouldPreserve
    }

    @MainActor
    private func shouldPreserveKeyboardStateForAppTransition(_ notification: Notification) -> Bool {
        if !isPreservingSoftwareKeyboardForAppTransition {
            guard isAnyInputViewPresented,
                  isAppOrSceneTransitioningAway else {
                return false
            }
            beginAppTransitionKeyboardPreservationIfNeeded(autoClearIfAppStaysActive: true)
        }

        guard let userInfo = notification.userInfo,
              let keyboardFrameEnd = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            noteAppTransitionHide()
            return true
        }
        let shouldPreserve = visibleKeyboardHeight(for: keyboardFrameEnd) <= 0
        if shouldPreserve { recordAppTransitionKeyboardFrame(keyboardFrameEnd) }
        return shouldPreserve
    }

    /// Read live rather than from `isHardwareKeyboard`: the connect
    /// notification may not have landed yet when the latch releases.
    @MainActor
    private var hardwareKeyboardAttachedNow: Bool {
        #if os(visionOS)
        return isHardwareKeyboard
        #else
        return isMacOSCompatibilityMode || GCKeyboard.coalesced != nil
        #endif
    }

    /// Whether the hardware keyboard came or went since the latch armed.
    /// visionOS only learns it from frame height, so judge the held frame.
    @MainActor
    private func hardwareKeyboardChanged(for frame: CGRect) -> Bool {
        #if os(visionOS)
        return (frame.height < Self.visionOSHardwareKeyboardMaxHeight) != appTransitionHardwareKeyboardAtArm
        #else
        return hardwareKeyboardAttachedNow != appTransitionHardwareKeyboardAtArm
        #endif
    }

    /// The keyboard's own scene is active, not just the app: another iPad
    /// window can be foreground-active while the input owner's scene is not.
    @MainActor
    private var inputSceneIsActive: Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        guard let scene = inputOwnerWindow?.windowScene else { return true }
        return scene.activationState == .foregroundActive
    }

    @MainActor
    private var isAppOrSceneTransitioningAway: Bool {
        if UIApplication.shared.applicationState != .active {
            return true
        }

        return inputOwnerWindow?.windowScene?.activationState == .foregroundInactive
    }

    @MainActor
    private func isSoftwareKeyboardFrameVisible(_ keyboardFrame: CGRect) -> Bool {
        visibleKeyboardHeight(for: keyboardFrame) > Self.softwareKeyboardHeightThreshold
    }

    /// On-screen height of the last applied keyboard frame, accessory included.
    @MainActor
    var currentVisibleKeyboardHeight: CGFloat { visibleKeyboardHeight(for: keyboardFrame) }

    @MainActor
    private static var activeKeyWindow: UIWindow? {
        UIApplication.shared.connectedScenes.lazy
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow
    }

    @MainActor
    private func visibleKeyboardHeight(for keyboardFrame: CGRect) -> CGFloat {
        #if os(visionOS)
        return keyboardFrame.height
        #else
        // No owner yet (a SwiftUI field on a cold start): measure against the
        // active key window rather than reporting the keyboard hidden.
        guard let window = inputOwnerWindow ?? Self.activeKeyWindow else { return 0 }
        let localFrame = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
        return TerminalKeyboardGeometry.overlapHeight(
            keyboard: localFrame, container: window.bounds, requireFullWidth: false)
        #endif
    }
}

extension Notification.Name {
    /// Posted once per keyboard show/hide when held terminal resizes may flush.
    static let keyboardLayoutDidSettle = Notification.Name("com.rootshell.keyboardLayoutDidSettle")
    /// Posted when the overlay keyboard-preservation latch releases.
    /// Terminals that dropped size pushes while it was armed flush their
    /// current bounds (self-deduping) on receipt.
    static let overlayKeyboardPreservationEnded = Notification.Name("com.rootshell.overlayKeyboardPreservationEnded")
}
