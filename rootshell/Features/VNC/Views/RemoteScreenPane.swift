//
//  RemoteScreenPane.swift
//  rootshell
//
//  What MainView, the full-screen takeover, the keyboard toolbar and the
//  brightness HUD need from a remote-screen pane, so Screen Sharing and
//  KVM panes share them.
//

import Combine
import SwiftUI
import UIKit
import rootshellVNC

@MainActor
protocol RemoteScreenPane: ConnectionPane {

    /// The full-screen takeover's failure card text, or nil when the pane
    /// shows its own recovery prompt. Observable through `withObservationTracking`.
    var fullScreenFailureMessage: String? { get }
    /// A failure before the session started, which the session state never shows.
    var launchErrorMessage: String? { get }
    var canRetryLaunch: Bool { get }
    var wantsBackgroundKeepaliveGrace: Bool { get }
    func resumePresentationAfterForeground()
    func nudgeRetryAfterForeground()
    func retryLaunch()
    func retryRemoteConnection()
    func cancelFailedConnection()

    /// The external display presenter's slot for this pane's HUD bar, while
    /// this is the remote screen it presents.
    var hudSlot: VNCHUDSlot? { get set }

    /// Renderers whose video layers this pane shows, for live mirrors.
    var videoRenderers: [VideoBandLayerRenderer] { get }
    /// Whether the pane's picture layers show this connection live. A
    /// reconnecting or retired connection keeps its last frame on them.
    var presentsLivePicture: Bool { get }

    var keyboardCapture: VNCKeyboardCapture { get }
    var keyboardCoordinator: VNCKeyboardAccessoryCoordinator? { get }
    var effectiveKeyboardToolbarPreference: VNCConnectionConfig.KeyboardToolbarPreference { get }
    /// Whose toolbar layout the pane's keyboard toolbar shows.
    var keyboardToolbarContext: ToolbarContext { get }
    var usesAppleModifierConvention: Bool { get }
    /// Observable through `withObservationTracking`.
    var remoteSessionIsConnected: Bool { get }
    func captureKeyboard()
    func sendKeyboardToolbarKeysym(down: Bool, keysym: UInt32)
    func pasteFromKeyboardToolbar()
    func typePasswordFromKeyboardToolbar(pressingReturn: Bool)
    @discardableResult
    func routeReservedKeyboardShortcutToVNC(_ shortcut: VNCReservedKeyboardShortcut) -> Bool

    var fullScreenController: PaneFullScreenController? { get set }
    func refreshDisplayLayout()
    func fullScreenDidEnter()
    func fullScreenDidSuspendForTabChange()
    func rehostHostingController(under parent: UIViewController)
    func rehostHostingControllerToCurrentAncestor()

    var brightnessHUDHost: UIHostingController<BrightnessBoostHUDView>? { get set }
    var brightnessHUDHideTask: Task<Void, Never>? { get set }

    /// Run the saved pre-disconnect action, then `disconnect`. Only an
    /// intentional close comes through here; never calls `disconnect` when
    /// the user chooses to stay connected.
    func runPreDisconnectAction(then disconnect: @escaping @MainActor () -> Void)
}

/// A pre-disconnect action in progress, or failed and waiting on the user.
enum RemoteScreenPreDisconnectPhase: Equatable {
    case running
    case failed(String)
}

extension RemoteScreenPane {
    var canRetryLaunch: Bool { true }

    var keyboardToolbarContext: ToolbarContext { .screenSharing }

    /// A transformed pane travels under the phone's safe edges as the
    /// overview pans. The stage already reserves those edges and the keyboard.
    var remoteSafeAreaRegions: SafeAreaRegions {
        ExternalDisplayPresentation.contentScale(forWindow: windowId) == nil ? .all : []
    }

    /// Presenting, the pane is scaled to fit the device, which would shrink
    /// a HUD drawn over it. The presented pane's bar moves to the device's
    /// own slot; others in the window hide theirs.
    var hudPlacement: VNCHUDPlacement {
        if let hudSlot { return .slot(hudSlot) }
        return remoteSafeAreaRegions.isEmpty ? .hidden : .overlay
    }

    /// The full-screen takeover covers a Duo's side rail, whose column the
    /// window still reports as safe area; the HUD may dock at that edge.
    var hudSafeAreaEdges: Edge.Set {
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        // The UIKit HUD independently reads safeAreaInsets. Its docked
        // height feeds both the fitted framebuffer and Match Client.
        guard !remoteSafeAreaRegions.isEmpty else { return [] }
        return isDetachedForFullScreen && DuoHingeEvents.hasHinge ? .vertical : .all
        #else
        .all
        #endif
    }

    /// Chord for a rootshell-reserved shortcut sent to the remote computer.
    static func reservedShortcutChord(
        _ shortcut: VNCReservedKeyboardShortcut
    ) -> (key: Character, modifiers: VNCKeyboardModifiers) {
        switch shortcut {
        case .toggleTabSwitcher: ("\\", [.command, .shift])
        case .openSettings: (",", [.command])
        case .previousTab: ("[", [.command, .shift])
        case .nextTab: ("]", [.command, .shift])
        }
    }

    /// Mac: while captured with reserved shortcuts routed to the remote, the
    /// menu bar gives up rootshell's key equivalents. Re-arms on every change.
    func observeMenuShortcutForwarding() {
        #if targetEnvironment(macCatalyst)
        _ = withObservationTracking {
            (keyboardCapture.isCaptured, keyboardCapture.routesReservedHostShortcutsToVNC,
             keyboardCapture.remoteInputIsFirstResponder)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeMenuShortcutForwarding()
            }
        }
        reportMenuShortcutForwarding()
        #endif
    }

    /// Also called on window moves, which the observation cannot see. A
    /// local prompt can hold the keyboard with capture still on.
    func reportMenuShortcutForwarding() {
        #if targetEnvironment(macCatalyst)
        MenuShortcutState.shared.setRemoteScreenPane(self, forwardsShortcuts:
            keyboardCapture.isCaptured && keyboardCapture.routesReservedHostShortcutsToVNC
                && keyboardCapture.remoteInputIsFirstResponder)
        #endif
    }
}
