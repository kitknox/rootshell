//
//  TerminalView.swift
//  rootshell
//
//  Metal-based terminal view for iOS with Swift-managed PTY
//

import UIKit
import SwiftUI
import Combine
import os
import GhosttyKit
import UserNotifications
import UniformTypeIdentifiers
#if targetEnvironment(macCatalyst)
import AppKit
#endif

extension Ghostty {

    /// Controls whether the physical Option key acts as terminal Alt/Meta (sends ESC prefix)
    /// or as a character-producing modifier (sends OS-translated character, e.g., @ for ⌥L on German).
    /// Matches Ghostty's `macos-option-as-alt` setting.
    enum OptionKeyAsAlt: String, CaseIterable, Sendable {
        case off = "off"        // Option produces OS characters (default, correct for international layouts)
        case on = "on"          // Both Option keys act as terminal Alt (ESC prefix)
        case left = "left"      // Only left Option acts as Alt
        case right = "right"    // Only right Option acts as Alt

        var displayName: String {
            switch self {
            case .off: return "Off"
            case .on: return "Both"
            case .left: return "Left Only"
            case .right: return "Right Only"
            }
        }

        var description: String {
            switch self {
            case .off: return "Option key produces characters (e.g., @ { } on international layouts)"
            case .on: return "Both Option keys send ESC prefix (terminal Alt/Meta)"
            case .left: return "Left Option sends ESC prefix, Right Option produces characters"
            case .right: return "Right Option sends ESC prefix, Left Option produces characters"
            }
        }
    }

    /// Tracks which physical Option key is currently held down.
    enum HeldOptionSide {
        case none, left, right, both
    }

    /// Tracks which physical Control key is currently held down.
    enum HeldControlSide {
        case none, left, right, both
    }

    /// The UIView implementation for a terminal surface on iOS
    class TerminalView: SplitPaneView, UITextInput {

        typealias RestorationState = TerminalPaneState.RestorationState

        struct SelectionCell: Equatable {
            let col: Int
            let row: Int

            var tuple: (col: Int, row: Int) {
                (col: col, row: row)
            }
        }


        // MARK: - Properties

        /// Standard terminal control character mappings for Ctrl+key.
        /// Based on xterm/VT tradition: Ctrl sends char & 0x1F for @-_ range,
        /// digits map via their shifted equivalents on US keyboard layout.
        static let controlCharacterMap: [Character: UInt8] = [
            " ": 0,    // NUL
            "@": 0,    // NUL
            "2": 0,    // NUL (Shift+2 = @)
            "[": 27,   // ESC
            "\\": 28,  // FS
            "]": 29,   // GS
            "^": 30,   // RS
            "6": 30,   // RS  (Shift+6 = ^)
            "_": 31,   // US
            "-": 31,   // US  (Shift+- = _)
            "/": 31,   // US
            "?": 127,  // DEL
            "8": 127,  // DEL
            "`": 0,    // NUL
        ]

        /// Returns the shifted version of a character using the shared fallback.
        static func shiftedCharacter(_ char: Character) -> Character {
            HardwareKeyboardText.shiftedCharacter(char)
        }

        /// Navigation keys whose modified forms need Ghostty's encoder.
        /// Arrows keep their own path so Cmd still maps to the Alt bit.
        static let navigationKeyHIDUsageMap: [String: UIKeyboardHIDUsage] = [
            "\u{1B}[H": .keyboardHome, "\u{1B}[F": .keyboardEnd,
            "\u{1B}[5~": .keyboardPageUp, "\u{1B}[6~": .keyboardPageDown,
            "\u{1B}[3~": .keyboardDeleteForward, "\u{1B}[2~": .keyboardInsert
        ]

        /// Named keys as the toolbar and terminal keyboard send them.
        static let softwareKeyHIDUsageMap: [String: UIKeyboardHIDUsage] = [
            "\r": .keyboardReturnOrEnter, "\t": .keyboardTab,
            "\u{7f}": .keyboardDeleteOrBackspace,
            "\u{1b}[A": .keyboardUpArrow, "\u{1b}[B": .keyboardDownArrow,
            "\u{1b}[C": .keyboardRightArrow, "\u{1b}[D": .keyboardLeftArrow,
            "\u{1b}[H": .keyboardHome, "\u{1b}[F": .keyboardEnd,
            "\u{1b}[5~": .keyboardPageUp, "\u{1b}[6~": .keyboardPageDown,
            "\u{1b}[3~": .keyboardDeleteForward
        ]

        /// 1 through 12 for "F1" through "F12", as the terminal keyboard names them.
        static func softwareFunctionKeyNumber(_ key: String) -> Int? {
            guard key.hasPrefix("F"), let number = Int(key.dropFirst()), (1...12).contains(number) else { return nil }
            return number
        }

        static func softwareFunctionKeyUsage(_ number: Int) -> UIKeyboardHIDUsage? {
            UIKeyboardHIDUsage(rawValue: UIKeyboardHIDUsage.keyboardF1.rawValue + number - 1)
        }

        /// Maps characters to HID usages for routing virtual keyboard
        /// key presses through Ghostty's key encoding pipeline.
        /// This enables proper CSI u / kitty protocol encoding for modified keys.
        static let characterHIDUsageMap: [Character: UIKeyboardHIDUsage] = {
            var map: [Character: UIKeyboardHIDUsage] = [
                "-": .keyboardHyphen,
                ";": .keyboardSemicolon,
                "/": .keyboardSlash,
                "`": .keyboardGraveAccentAndTilde,
                "[": .keyboardOpenBracket,
                "]": .keyboardCloseBracket,
                "\\": .keyboardBackslash,
                "=": .keyboardEqualSign,
                "'": .keyboardQuote,
                ",": .keyboardComma,
                ".": .keyboardPeriod,
                " ": .keyboardSpacebar,
            ]
            // a-z
            let letters: [(Character, UIKeyboardHIDUsage)] = [
                ("a", .keyboardA), ("b", .keyboardB), ("c", .keyboardC),
                ("d", .keyboardD), ("e", .keyboardE), ("f", .keyboardF),
                ("g", .keyboardG), ("h", .keyboardH), ("i", .keyboardI),
                ("j", .keyboardJ), ("k", .keyboardK), ("l", .keyboardL),
                ("m", .keyboardM), ("n", .keyboardN), ("o", .keyboardO),
                ("p", .keyboardP), ("q", .keyboardQ), ("r", .keyboardR),
                ("s", .keyboardS), ("t", .keyboardT), ("u", .keyboardU),
                ("v", .keyboardV), ("w", .keyboardW), ("x", .keyboardX),
                ("y", .keyboardY), ("z", .keyboardZ),
            ]
            for (ch, key) in letters { map[ch] = key }
            // 0-9
            let digits: [UIKeyboardHIDUsage] = [
                .keyboard0, .keyboard1, .keyboard2, .keyboard3, .keyboard4,
                .keyboard5, .keyboard6, .keyboard7, .keyboard8, .keyboard9,
            ]
            for (i, key) in digits.enumerated() {
                map[Character("\(i)")] = key
            }
            return map
        }()

        // MARK: Identity

        // Reparenting keeps the same live surface. Both later configuration
        // pushes and the current colors must follow its new tab.
        override var containingTabID: UUID? {
            didSet {
                guard oldValue != containingTabID, let surface, let app = ghosttyAppRef else { return }
                if let containingTabID {
                    app.registerSurfaceTab(surface, tabId: containingTabID)
                } else {
                    app.unregisterSurfaceTab(surface)
                }
                app.refreshSurfaceTheme(surface, tabId: containingTabID, windowId: windowId)
            }
        }

        /// Window ID this terminal belongs to
        var windowId: String

        /// Whether the containing tab is currently visible (selected).
        /// Used to set initial occlusion state when surface is created.
        var isTabVisible: Bool = true

        /// Bumped on every screen change. The git diff panel polls only
        /// while this moves, since output is when files change.
        var surfaceContentSerial: UInt64 = 0

        /// Whether tab/window state has explicitly supplied `isTabVisible`.
        /// Before a surface exists, `setOcclusion` records the desired state
        /// here so surface creation never has to assume every new tab is visible.
        var hasExplicitTabVisibility = false

        /// Last focus state sent to Ghostty for the current `surface`; avoids
        /// duplicate `ghostty_surface_set_focus` + `ghostty_surface_refresh`
        /// dispatches when both `focusDidChange` and `becomeFirstResponder` /
        /// `resignFirstResponder` run during the same tab switch.
        var lastAppliedGhosttyFocus: Bool?

        /// Cached subview count at the last `clearInputAssistantsRecursively`
        /// walk so repeated `becomeFirstResponder` calls skip redundant tree walks.
        private var lastClearedInputAssistantSubviewCount: Int?

        /// Whether MainView is presenting terminal effects for this pane's
        /// rendered split tree. Mixed VNC/terminal layouts disable effects for
        /// the whole visible tree, including effect-owned safe-area behavior.
        var terminalEffectsEnabled: Bool = true {
            didSet {
                guard terminalEffectsEnabled != oldValue else { return }
                #if !targetEnvironment(macCatalyst) && !os(visionOS)
                refreshBottomInset()
                #endif
            }
        }

        /// The Duo front side-rail layout gives the grid a full-height column.
        /// Reset by the split host when folding or switching rendering modes.
        var reservesBottomSafeArea = true {
            didSet {
                guard reservesBottomSafeArea != oldValue else { return }
                #if !targetEnvironment(macCatalyst) && !os(visionOS)
                refreshBottomInset()
                #endif
            }
        }

        /// Points this terminal draws below its pane, under a glass toolbar and
        /// the keyboard. Part of the bottom inset, so only scrollback is drawn there.
        /// A split can replace the wrapper while retaining this terminal. Read
        /// its current reservation even when the new top pane starts at zero.
        var bottomUnderlap: CGFloat { enclosingTerminalScrollView?.bottomUnderlap ?? 0 }

        /// Window-space y of the safe-area top when the Duo inner side-rail
        /// layout extends the surface under it (0 otherwise). The grid starts
        /// below it while scrollback fills the band.
        private var lastMultiplexerTopInset: CGFloat = 0
        var topSafeEdge: CGFloat = 0 {
            didSet {
                guard topSafeEdge != oldValue else { return }
                #if !targetEnvironment(macCatalyst) && !os(visionOS)
                refreshBottomInset()
                #endif
            }
        }

        /// App-level presentations, such as settings and sheets, occlude
        /// selection handle overlays before UIKit has attached a modal VC.
        var selectionUIExternallyOccluded: Bool = false

        /// Set while this tab is sliding during an app-tab swipe. The selection
        /// handles are window-anchored and can't follow the SwiftUI `.offset(x:)`
        /// slide, so they're suppressed for the duration and recreated at the
        /// settled position when the slide lands (avoids a wrong-place flash).
        var selectionUISwipeSuppressed: Bool = false

        /// Notification identifiers for desktop notifications (for cleanup on focus)
        private var notificationIdentifiers: Set<String> = []

        /// Cancellables for Combine subscriptions
        var cancellables = Set<AnyCancellable>()
        
        // Window focus observers (multi-window cursor syncing)
        private weak var observedWindow: UIWindow?
        private weak var observedScene: UIScene?
        private var windowFocusObservers: [NSObjectProtocol] = []
        private var windowActiveOverride: Bool?

        /// True while a keyboard-owning overlay (the vertical tab sidebar, the
        /// connection sidebar, any sheet — see `MainView.isAnySheetPresented`)
        /// is up in this window. A single per-window gate, set synchronously by
        /// MainView through `setOverlayOwnsKeyboard`, that makes this terminal
        /// physically refuse first responder so the overlay's own field owns
        /// the keyboard without contention. This is what makes focus
        /// deterministic across rapid sidebar toggles: every async first-
        /// responder claimer funnels through `becomeFirstResponder()`, which
        /// honors this flag at fire time, so stale retries from a prior toggle
        /// cycle can never land first responder in the wrong place.
        private var sceneOverlayOwnsKeyboard = false
        private weak var paneZoomKeyboardOwner: AnyObject?
        weak var revealedGatewayModel: TabsModel?
        private(set) var waitingForGatewayReveal = false
        private var passwordPromptOwnsKeyboard = false
        var overlayOwnsKeyboard: Bool {
            sceneOverlayOwnsKeyboard || paneZoomKeyboardOwner != nil || waitingForGatewayReveal
                || passwordPromptOwnsKeyboard
        }

        /// The reconnect password prompt covers this pane and its field needs
        /// the keyboard, so late focus passes here must not take it back.
        private func syncPasswordPromptKeyboardOwnership() {
            var prompting = false
            if case .needsPassword = restorationState { prompting = true }
            guard prompting != passwordPromptOwnsKeyboard else { return }
            let wasOwned = overlayOwnsKeyboard
            passwordPromptOwnsKeyboard = prompting
            updateOverlayKeyboardOwnership(wasOwned: wasOwned)
        }

        /// A restored gateway can have logical focus before its controller
        /// covers the shell. Keep the keyboard away from the unseen terminal.
        func setWaitingForGatewayReveal(_ waiting: Bool, restoreFocus: Bool) {
            let wasOwned = overlayOwnsKeyboard
            waitingForGatewayReveal = waiting
            updateOverlayKeyboardOwnership(wasOwned: wasOwned, restoreFocus: restoreFocus)
        }

        /// Pre-resign snapshot of `reservedKeyboardToolbarHeightAtBottom`,
        /// held while an overlay owns the keyboard. The live computation
        /// requires first responder, so the overlay-driven resign alone would
        /// zero the toolbar reserve and bounce the terminal's bottom padding
        /// even when no software keyboard is involved (hardware keyboard /
        /// toolbar-only mode). Cleared when first responder returns or the
        /// post-overlay reconcile resolves without us.
        private var overlayLatchedToolbarReserve: CGFloat = 0

        // MARK: Published / Observable State

        /// Pane-scoped `@Observable` state shared with SwiftUI overlays,
        /// `TabModel`, and `TerminalScrollView`.
        let state = TerminalPaneState()

        /// The current title of the surface
        var title: String {
            get { state.title }
            set { state.title = newValue }
        }

        /// Title set by the user via the context menu (overrides session-provided title)
        var userOverrideTitle: String? {
            get { state.userOverrideTitle }
            set { state.userOverrideTitle = newValue }
        }

        /// Title provided by the terminal session (from escape sequences)
        var sessionProvidedTitle: String? {
            get { state.sessionProvidedTitle }
            set { state.sessionProvidedTitle = newValue }
        }

        /// A shell title emitted as an echo of an attach command typed by the app.
        var pendingCommandEcho: (command: String, until: Date)? {
            get { state.pendingCommandEcho }
            set { state.pendingCommandEcho = newValue }
        }

        static var commandEchoTitleWindow: TimeInterval { TerminalPaneState.commandEchoTitleWindow }
        static var commandEchoMatchPrefix: Int { TerminalPaneState.commandEchoMatchPrefix }

        /// Consumes a matching, one-shot command echo.
        func consumesCommandEcho(_ title: String) -> Bool {
            state.consumesCommandEcho(title)
        }

        /// Deadline for suppressing titles from a briefly exposed fallback shell.
        var titleSuppressedUntil: Date? {
            get { state.titleSuppressedUntil }
            set { state.titleSuppressedUntil = newValue }
        }

        func suppressesTitleUpdate() -> Bool {
            state.suppressesTitleUpdate()
        }

        /// Most recent working directory the terminal has reported.
        var sessionProvidedPwd: String? {
            get { state.sessionProvidedPwd }
            set {
                guard let directory = newValue else { return }
                let target = TerminalConnectionOwner.targetKey(for: connectionConfig)
                state.recordSessionWorkingDirectory(directory, targetKey: target)
            }
        }

        /// Folders the shell has reported on its current host, newest first.
        /// Relative paths in older output were printed from one of these.
        var recentWorkingDirectories: [String] {
            let target = TerminalConnectionOwner.targetKey(for: connectionConfig)
            return state.recentWorkingDirectories(forTargetKey: target)
        }

        /// The current working directory
        var pwd: String? {
            get { state.pwd }
            set { state.pwd = newValue }
        }

        /// The cell size of this surface
        var cellSize: CGSize {
            get { state.cellSize }
            set {
                if state.cellSize != newValue {
                    state.cellSize = newValue
                }
            }
        }

        /// Health state of the surface
        var healthy: Bool {
            get { state.healthy }
            set {
                if state.healthy != newValue {
                    state.healthy = newValue
                }
            }
        }

        /// Any error while initializing the surface
        var error: Error? {
            get { state.error }
            set { state.error = newValue }
        }

        /// Search state for scrollback search
        var searchState: Ghostty.SearchState? {
            get { state.searchState }
            set { state.searchState = newValue }
        }

        /// Whether mouse capture mode is currently active (tmux, vim mouse mode)
        /// Used to hide scroll bars since they cannot be rendered correctly in capture mode
        var isMouseCaptured: Bool {
            get { state.isMouseCaptured }
            set { state.isMouseCaptured = newValue }
        }

        /// Server-rendered panes own scrollback even when the application does
        /// not capture the pointer. Keep scroll routing separate from selection.
        var usesHerdrFallbackScrolling: Bool {
            get { state.usesHerdrFallbackScrolling }
            set { state.usesHerdrFallbackScrolling = newValue }
        }
        var herdrEndpointPane: HerdrEndpointPane?
        var herdrHostTheme: HerdrHostTheme?
        var herdrThemeDeliveryID = UUID()
        var herdrHostWindowFocused: Bool { windowIsActiveForFocus() }

        var hasTerminalTextSelection: Bool {
            if let herdrEndpointPane { return herdrEndpointPane.hasSelection }
            return surface.map { ghostty_surface_has_selection($0) } ?? false
        }

        /// User-toggled override that force-disables mouse reporting for this terminal.
        /// When active, native text selection and scrolling work even when the
        /// terminal program has mouse reporting enabled (tmux, vim, etc.).
        /// This uses ghostty's built-in `toggle_mouse_reporting` action which sets
        /// `config.mouse_reporting = false`, making `ghostty_surface_mouse_captured()`
        /// return false and suppressing mouse protocol reports at the ghostty level.
        var mouseCaptureOverrideActive: Bool = false

        /// Latest progress report received while backgrounded; published by
        /// `replayCachedSessionStateOnForeground()`.
        var backgroundProgressReport: Ghostty.Action.ProgressReport? {
            get { state.backgroundProgressReport }
            set { state.backgroundProgressReport = newValue }
        }

        /// Background a program set with OSC 11. Ghostty keeps it across config
        /// changes until OSC 111, which reports the configured color back.
        var programBackgroundRGB: SIMD3<UInt8>?

        /// OSC 7501 program status records for this pane.
        var programStatusRecords: ProgramStatusRecords {
            get { state.programStatusRecords }
            set { state.programStatusRecords = newValue }
        }

        /// True while the progress indicator shows OSC 7501 progress, so only
        /// that progress is removed when the program's work ends.
        var programStatusOwnsProgress: Bool {
            get { state.programStatusOwnsProgress }
            set { state.programStatusOwnsProgress = newValue }
        }

        /// One identity per source; the highest source wins
        /// (`TerminalView+ForegroundProgram`).
        var foregroundProgramSources: [ForegroundProgram.Source: ForegroundProgram] {
            get { state.foregroundProgramSources }
            set { state.foregroundProgramSources = newValue }
        }
        /// OSC 7501 records the shell sends about itself and its command.
        var shellProgramReports: ShellProgramReports {
            get { state.shellProgramReports }
            set { state.shellProgramReports = newValue }
        }
        /// The replaced session's records, kept until the new session is
        /// ready in case it resumed the same remote PTY.
        var previousSessionShellReports: ShellProgramReports? {
            get { state.previousSessionShellReports }
            set { state.previousSessionShellReports = newValue }
        }
        var foregroundProgramCardTask: Task<Void, Never>?
        var localForegroundProbeTask: Task<Void, Never>?
        /// Last resolved local foreground group; a new one means a new job.
        var localForegroundProcessGroup: Int32?
        var loginShellProbeTask: Task<Void, Never>?

        /// Progress report state (for OSC 9;4 progress indicators)
        var progressReport: Ghostty.Action.ProgressReport? {
            get { state.progressReport }
            set { state.progressReport = newValue }
        }

        /// Surface size information
        var surfaceSize: ghostty_surface_size_s? {
            guard let surface = self.surface else { return nil }
            return ghostty_surface_size(surface)
        }
        
        /// The grid the surface's terminal is at, or nil when it is busy or has
        /// none yet. Read without waiting, so it is safe on the main actor.
        var appliedTerminalGrid: (cols: Int, rows: Int)? {
            guard let surface else { return nil }
            var cols: UInt16 = 0
            var rows: UInt16 = 0
            guard ghostty_surface_terminal_grid(surface, &cols, &rows) else { return nil }
            return (Int(cols), Int(rows))
        }

        // MARK: Session State

        var surface: ghostty_surface_t? {
            didSet {
                if surface != oldValue { invalidateWritingAssistance(resetDocument: true) }
            }
        }
        var ghosttyApp: Ghostty.App?

        /// When set, this view renders a tmux control mode PANE rather than
        /// running its own session. Its surface is created via
        /// `ghostty_surface_new_tmux_pane` bound to the viewer-owner's pane
        /// terminal (single-terminal model): it has no PTY/pipe and no
        /// `TerminalSession`. Keyboard/text input flows to the tmux backend,
        /// which relays it to the parent as `send-keys`. Must be assigned
        /// before the view is added to a window (before `createSurface`).
        struct TmuxPaneBinding {
            let parentSurface: ghostty_surface_t
            /// Stable identity of the gateway terminal that owns `parentSurface`
            /// (the gateway view's `uuid`, == its `TmuxController.ownerTerminalUUID`),
            /// captured at bind time. `parentSurface` is a raw pointer whose ADDRESS
            /// can be reused by an unrelated surface after the gateway is freed, so a
            /// pointer-value lookup alone can resolve the wrong terminal (ABA). Code
            /// that resolves the gateway from `parentSurface` must confirm the
            /// resolved view's `uuid` equals this before trusting it.
            /// (id=tmux-stale-parent-surface)
            let parentUUID: UUID
            let windowId: Int
            let paneId: Int
            let viewerTerminal: UnsafeMutableRawPointer?
            let viewerPane: UnsafeMutableRawPointer?
        }
        var tmuxPaneBinding: TmuxPaneBinding? {
            didSet {
                invalidateWritingAssistance(resetDocument: true)
                if tmuxPaneBinding == nil {
                    tmuxReportedPaneTitle = nil
                    tmuxReportedCurrentCommand = nil
                }
                if (tmuxPaneBinding == nil) != (oldValue == nil) {
                    syncProjectedRemotePortMonitor()
                }
                refreshPanePresentationTitle(immediate: true)
            }
        }
        var isTmuxPane: Bool { tmuxPaneBinding != nil }

        /// When set, this view renders one herdr control-mode pane: its
        /// surface is an ordinary external-IO pipe surface fed by the
        /// gateway's HerdrController (raw terminal bytes in, keystrokes out
        /// as `terminal.input`). Keyed by herdr's terminal id, which survives
        /// pane moves; pane and tab ids are rebound as herdr reports them.
        struct HerdrPaneBinding: Equatable {
            let gatewayUUID: UUID
            let terminalId: String
            var paneId: String
            var tabId: String
        }
        var herdrPaneBinding: HerdrPaneBinding? {
            didSet {
                if herdrPaneBinding?.terminalId != oldValue?.terminalId
                    || herdrPaneBinding?.gatewayUUID != oldValue?.gatewayUUID {
                    endHerdrTitleAttachment()
                    herdrTitleState = HerdrPaneTitleState()
                    herdrTitlePublicationUptime = nil
                }
                if (herdrPaneBinding == nil) != (oldValue == nil) {
                    invalidateWritingAssistance(resetDocument: true)
                    syncProjectedRemotePortMonitor()
                    refreshPanePresentationTitle(immediate: true)
                }
                refreshImageFileAccess()
            }
        }
        var isHerdrPane: Bool { herdrPaneBinding != nil }

        /// When set, this view shows one herdr-core terminal attached through
        /// the gateway's HerdrCoreController. Keyed by the core's address.
        struct HerdrCorePaneBinding: Equatable {
            let gatewayUUID: UUID
            let address: String
        }
        var herdrCorePaneBinding: HerdrCorePaneBinding? {
            didSet { refreshImageFileAccess() }
        }
        var isHerdrCorePane: Bool { herdrCorePaneBinding != nil }

        /// When set, this view shows one Rex terminal block, fed by the
        /// RexController of its gateway pane. Its surface does not write
        /// keys: the controller sends them to the server as key events.
        struct RexPaneBinding: Equatable {
            let gatewayUUID: UUID
            let sessionID: String
            let blockID: String
            /// Keep the last confirmed placement through a view refresh.
            let host: String?
        }
        var rexPaneBinding: RexPaneBinding? {
            didSet {
                if (rexPaneBinding == nil) != (oldValue == nil) { syncRexKeyOutput() }
                refreshImageFileAccess()
            }
        }
        // Keep collecting live shell titles while a server label is in effect.
        var rexPaneLabel: String? {
            didSet {
                if oldValue != rexPaneLabel { refreshPanePresentationTitle(immediate: true) }
            }
        }
        var isRexPane: Bool { rexPaneBinding != nil }

        // Server snapshots report availability independently of local focus.
        // Restoring an available pane must preserve its current split dimming.
        var isRexPaneUnavailable = false {
            didSet { if oldValue != isRexPaneUnavailable { updatePaneOpacity() } }
        }
        /// Whether the next dimming change fades instead of snapping.
        var easesDimming = false
        var isDimmedInSplit = false {
            didSet { if oldValue != isDimmedInSplit { updatePaneOpacity() } }
        }

        private func updatePaneOpacity() {
            let focusOpacity = isDimmedInSplit ? SplitTreeHostingView.inactiveTerminalOpacity : 1
            let opacity = isRexPaneUnavailable ? 0.55 : focusOpacity
            guard easesDimming else {
                UIView.performWithoutAnimation { self.alpha = opacity }
                return
            }
            UIView.animate(withDuration: 0.28, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.alpha = opacity
            }
        }

        /// A terminal on a machine added to the core (`box/t7`): no file or
        /// exec route from here reaches its host.
        var isHerdrCoreMachinePane: Bool { herdrCorePaneBinding?.address.contains("/") == true }
        /// Set on the gateway view while it lists a herdr-core session.
        var herdrCoreController: HerdrCoreController?
        var herdrCoreGatewayHost: UIHostingController<HerdrCoreGatewayView>?
        /// The user detached; a transport reconnect leaves the shell alone.
        var herdrCoreAutoAttachSuppressed = false
        /// The status card over a shell whose connection carries a Rex server.
        var rexGatewayHost: UIHostingController<RexHostView>?
        /// The user disconnected Rex; a transport reconnect leaves the shell alone.
        var rexAutoAttachSuppressed = false
        /// The font size a Rex pane is drawn at while another client sizes
        /// its block larger than the pane shows at its own. Nil: its own.
        var rexFitFontSize: Double?
        var rexPinnedMetrics = RexGridPolicy.PinnedMetrics()
        /// A size found too large for a grid in a slot: growing back stops
        /// short of it, so rounding of the cell size cannot swing the size.
        var rexFitCeiling: (cols: Int, rows: Int, slot: CGSize, size: Double)?
        /// The fit font change the surface has not applied yet: until it
        /// has, its cell size belongs to the size before.
        var rexFitInFlight: (change: UInt64, size: Double?, skippedFit: Bool)?
        var rexFitChangeCount: UInt64 = 0
        var herdrTitleState = HerdrPaneTitleState()
        var herdrTitlePublicationUptime: TimeInterval?

        /// The grid herdr laid this pane out with. The split host keeps its
        /// partial-cell drawable remainder but never adds a server row/column.
        var herdrTargetGrid: (cols: Int, rows: Int)? {
            didSet {
                if herdrTargetGrid?.cols != oldValue?.cols || herdrTargetGrid?.rows != oldValue?.rows {
                    enclosingSplitHost?.setNeedsLayout()
                }
            }
        }

        /// A pane a multiplexer controller owns (tmux -CC or herdr control
        /// mode): local split edits must round-trip through the server.
        var isMultiplexerPane: Bool { isTmuxPane || isHerdrPane }

        /// The cwd a new local shell may start in. Multiplexer panes carry `.local()` but
        /// report their server's cwd, and a local gateway shell may just be running ssh,
        /// so they qualify only with evidence of a local client.
        var inheritableLocalDirectory: String? {
            guard case .local = connectionConfig else { return nil }
            if isRexPane {
                // A block's directory is the server's, which only a server
                // on this machine shares with a local shell.
                guard RexController.controller(for: self)?.endpoint.isLocal == true else { return nil }
                return rexWorkingDirectory
            } else if isHerdrPane {
                guard HerdrController.controller(for: self)?.gateway?
                        .localMultiplexerAttachmentForPersistence?.isHerdrControl == true else { return nil }
            } else if let binding = tmuxPaneBinding {
                guard TmuxWindowRegistry.gatewayView(ownerTerminalUUID: binding.parentUUID)?
                        .runsLocalTmuxClient == true else { return nil }
            }
            return pwd
        }

        /// The helper census, or tmux leading the PTY's foreground group, since the
        /// census is skipped with session persistence off.
        private var runsLocalTmuxClient: Bool {
            if localMultiplexerAttachmentForPersistence?.isTmuxControl == true { return true }
            #if targetEnvironment(macCatalyst)
            guard case .local = connectionConfig,
                  let group = (session as? CatalystLocalShellSession)?.foregroundProcessGroup() else { return false }
            return LocalForegroundProcessProbe.program(processGroup: group)?.name == "tmux"
            #else
            return false
            #endif
        }

        /// Per-pane identity queried from tmux. A projected tmux surface has a
        /// synthetic Ghostty title such as "Pane%196", so its ordinary OSC
        /// title publisher cannot be used as the pane label.
        var tmuxReportedPaneTitle: String? {
            didSet { refreshPanePresentationTitle() }
        }
        var tmuxReportedCurrentCommand: String? {
            didSet { refreshPanePresentationTitle() }
        }

        /// A multiplexer the app does NOT drive (raw `tmux`, `zellij`) is
        /// rendering into this surface, so one surface holds many logical
        /// windows. Agent detection reads a pane's screen assuming it is a
        /// single agent context; that assumption is false here, and every
        /// protection built on it inverts (the multiplexer owns the alternate
        /// screen for its whole attach, so presence never lapses; its status
        /// bar keeps activity permanently fresh, so completions never settle).
        /// Set by construction wherever the app knows it started or attached
        /// one, so nothing has to be inferred from the screen.
        /// (id=agent-attention-raw-mux)
        struct RawMultiplexerBinding: Equatable {
            let type: MultiplexerType
            /// Known when the app issued the attach; nil when the binding came
            /// from a corroborating screen signal.
            let sessionName: String?
            var tmuxSocket: TmuxSocketIdentity? = .defaultServer
            var tmuxSocketSelector: TmuxSocketIdentity?
            /// True once the multiplexer has actually taken the alternate
            /// screen. The binding is recorded at session-ready, before the
            /// remote command has run, so the surface is legitimately on the
            /// primary screen for a moment — releasing on that would undo the
            /// binding instantly. Only a primary frame AFTER ownership means
            /// the multiplexer detached or exited.
            var hasOwnedAltScreen: Bool = false
        }
        var rawMultiplexer: RawMultiplexerBinding?

        /// A transparent multiplexer identity that does not suppress agent
        /// attention or depend on alternate-screen ownership.
        var passthroughMultiplexer: RawMultiplexerBinding?

        var muxAutoStartFallback = MuxAutoStartFallbackState()

        nonisolated(unsafe) var tmuxDetachInProgressAtomic: Bool = false

        var isTmuxDetachInProgress: Bool {
            if tmuxDetachInProgressAtomic { return true }
            if tmuxController?.isDetaching == true { return true }
            guard let binding = tmuxPaneBinding,
                  let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface)
            else { return false }
            return controller.isDetaching
        }

        /// Set by the split-tree container (`SplitTreeHostingView.attach`) once it
        /// has positioned this pane at its real frame. Until then, `sizeDidChange`
        /// ignores size changes for a tmux pane: the view is born at an 800x600
        /// placeholder frame and `didMoveToWindow` fires `sizeDidChange` at that
        /// placeholder BEFORE the container assigns the real frame, which would
        /// send a tiny (~72x26) `resize-pane` to the tmux server and reflow the
        /// pane's scrollback narrow (a lossy wrap that survives the snap-back to
        /// full size). ROOTSHELL-TMUX (id=tmux-pane-defer-size-until-laid-out)
        var tmuxPaneContainerLaidOut: Bool = false

        /// Set by `TmuxController.prune` just before this pane view is torn
        /// down (its tmux pane no longer exists). A dying pane must never drive
        /// the server's window size again: an in-flight async `set_size` /
        /// `updatePTYSize` from teardown would otherwise push its transient
        /// (tiny) grid as the WINDOW size via `pushWindowSize` or the core's
        /// sole-pane `resize-pane` -> `refresh-client -C` rewrite, shrinking
        /// the tmux window for every attached client.
        /// ROOTSHELL-TMUX (id=tmux-pane-retired-no-size)
        var tmuxPaneRetired: Bool = false

        /// When this view's surface enters tmux control mode (it becomes the
        /// viewer-owner), this holds the controller that maps the tmux
        /// topology onto native tabs/splits. Created lazily on the first
        /// reconcile. nil for pane views and non-tmux sessions.
        var tmuxController: TmuxController?

        /// Set on the gateway view while it drives a herdr session in
        /// control mode. nil for pane views and non-herdr sessions.
        var herdrController: HerdrController?

        /// Every projected pane's shell inherits a live gateway's UUID, so
        /// it never identifies a single pane.
        var isLiveMultiplexerGateway: Bool {
            tmuxController?.isActive == true || herdrController?.didEnd == false
                || herdrCoreController?.didEnd == false
        }
        var herdrGatewayHost: UIHostingController<HerdrGatewayView>?
        /// Covers a projected pane another herdr client holds (single-owner servers).
        var herdrPaneControlHost: UIHostingController<HerdrPaneControlOverlay>?

        /// A takeover leaves this gateway at its shell until an explicit attach.
        /// Retained across transport reconnects for the lifetime of this view.
        var herdrAutoAttachSuppressed = false

        /// Gateway session object the transport rebinding in
        /// `applyTmuxReconcile` last ran for. A title-only batch on the same
        /// live object skips that rebinding. Weak, so a replaced session can
        /// never compare equal. ROOTSHELL-TMUX (id=tmux-title-only-fast-path)
        weak var tmuxReboundSession: AnyObject?

        /// Attached-session identity (GHOSTTY_ACTION_TMUX_SESSION_CHANGED)
        /// that arrived BEFORE the first reconcile created `tmuxController`
        /// (startup emits it alongside the first command, well before the
        /// topology). Flushed into the controller at creation
        /// (applyTmuxReconcile). ROOTSHELL-TMUX (id=tmux-session-info-stash)
        var pendingTmuxSessionInfo: (id: Int, name: String)?

        /// Pipe-writer overflow bytes reported while this surface shows
        /// gateway evidence (core control channel hooked, or a gateway
        /// restore/resume pending) but `tmuxController` is still nil — the
        /// drain-to-empty report can beat the first reconcile on a large -CC
        /// attach. Flushed into `resetForDiscard` at controller creation so
        /// the gapped control stream still heals; cleared on surface
        /// teardown. Never stashed for non-tmux surfaces.
        /// ROOTSHELL-TMUX (id=tmux-overflow-stash)
        var pendingTmuxOverflowBytes: Int = 0

        // PTY and session (SSH, Kubernetes, Console, EC2, or local shell).
        // Owned by `sessionController`; these are thin forwarders so the many
        // existing `self.session` / `self.pty` references across the view's
        // extensions keep compiling unchanged while the session domain is
        // peeled out incrementally. See `TerminalSessionController`.
        // Assigned in `init` (needs `self` as host), so implicitly unwrapped.
        private(set) var sessionController: TerminalSessionController!
        private(set) var surfaceController: TerminalSurfaceController!
        private(set) var inputController: TerminalInputController!
        private(set) var keyboardAccessoryController: TerminalKeyboardAccessoryController!
        var pty: TerminalPTY? {
            get { sessionController.pty }
            set { sessionController.pty = newValue }
        }
        var session: TerminalSession? {
            get { sessionController.session }
            set { sessionController.session = newValue }
        }
        var outputMonitorTask: Task<Void, Never>?
        var activeTransferTicketID: UUID?
        var transferAttachTask: Task<Void, Never>?

        /// One-shot: a shared file this tab should open in the editor once
        /// its local shell starts (see FileOpenCoordinator). Consumed (nilled)
        /// by TerminalSessionController when the session is built, so session
        /// restores/reconnects never re-launch the editor.
        var pendingFileToOpen: String?
        /// Optional explicit editor command (`vim`, `hx`) paired with `pendingFileToOpen`.
        var pendingEditorCommand: String?

        /// One-shot: a command (AppleScript `with command`) typed into the
        /// local shell once it starts. Consumed by TerminalSessionController.
        var pendingStartupCommand: String?

        /// One-shot: the next local PTY runs this in place of the login shell,
        /// so a zmx switch replaces the pane's client. Consumed by
        /// TerminalSessionController.
        var pendingLocalShellCommand: String?

        // MARK: UI State

        // Keyboard toolbar
        var keyboardAccessory: KeyboardAccessoryView? {
            get { keyboardAccessoryController?.keyboardAccessory }
            set { keyboardAccessoryController?.keyboardAccessory = newValue }
        }
        #if os(visionOS)
        weak var externalToolbar: KeyboardToolbarView? {
            get { keyboardAccessoryController?.externalToolbar }
            set { keyboardAccessoryController?.externalToolbar = newValue }
        }
        #endif
        var shouldShowKeyboardToolbar: Bool {
            get { keyboardAccessoryController?.shouldShowKeyboardToolbar ?? false }
            set { keyboardAccessoryController?.shouldShowKeyboardToolbar = newValue }
        }
        var activeKeyboardModifiers: KeyModifiers {
            // Resolved touch text must not acquire modifiers pressed after its contact began.
            get { touchKeyboardInputDepth > 0 ? [] : (keyboardAccessoryController?.activeKeyboardModifiers ?? []) }
            set { keyboardAccessoryController?.activeKeyboardModifiers = newValue }
        }

        var activeToolbarView: KeyboardToolbarView? {
            keyboardAccessoryController?.activeToolbarView
        }
        var reservesKeyboardToolbarAtBottom: Bool {
            keyboardAccessoryController?.reservesKeyboardToolbarAtBottom ?? false
        }
        override var keyboardAccessoryFrameInScreen: CGRect? {
            guard reservesKeyboardToolbarAtBottom else { return nil }
            return keyboardAccessoryController?.keyboardAccessoryFrameInScreen
        }
        override var dockedTouchKeyboardFrameInScreen: CGRect? {
            keyboardAccessoryController?.dockedTouchKeyboardFrameInScreen
        }
        override var allowsKeyboardUnderlap: Bool {
            keyboardAccessoryController?.allowsKeyboardUnderlap ?? false
        }
        override var reservedKeyboardToolbarHeightAtBottom: CGFloat {
            // Hold the pre-resign reserve while an overlay owns the keyboard so
            // bottom padding doesn't collapse and re-grow across the round trip.
            if !isFirstResponder, overlayLatchedToolbarReserve > 0 {
                return overlayLatchedToolbarReserve
            }
            return keyboardAccessoryController?.reservedKeyboardToolbarHeightAtBottom ?? 0
        }
        override var defersBottomSystemGestureForKeyboardToolbar: Bool {
            keyboardAccessoryController?.defersBottomSystemGesture ?? false
        }
        var showComposeOverlay: Bool {
            get { state.showComposeOverlay }
            set { state.showComposeOverlay = newValue }
        }
        var composeText: String {
            get { state.composeText }
            set { state.composeText = newValue }
        }
        weak var activeComposeTextView: UITextView? {
            get { state.activeComposeTextView }
            set { state.activeComposeTextView = newValue }
        }
        var toolbarOnlyMode: Bool {
            get { keyboardAccessoryController?.toolbarOnlyMode ?? false }
            set { keyboardAccessoryController?.toolbarOnlyMode = newValue }
        }
        // Set by long-pressing the dismiss chevron: keyboard stays hidden across
        // terminal taps and focus changes until the chevron is tapped again.
        var keyboardPinnedHidden: Bool {
            keyboardAccessoryController?.keyboardPinnedHidden ?? false
        }
        var keyboardToolbarCollapsed: Bool {
            get { keyboardAccessoryController?.keyboardToolbarCollapsed ?? false }
            set { keyboardAccessoryController?.keyboardToolbarCollapsed = newValue }
        }
        var dismissTapStartPoint: CGPoint? {
            get { keyboardAccessoryController?.dismissTapStartPoint }
            set { keyboardAccessoryController?.dismissTapStartPoint = newValue }
        }
        /// Bumped by every input path (bytes, key events, pastes) except on-device
        /// dictation's own delivery, which compares it to spot typing since.
        var userInputGeneration: UInt64 = 0
        /// Whether AI Agent overlay is visible for this terminal's tab (suppresses keyboard toolbar)
        var aiAgentOverlayActive: Bool = false {
            didSet {
                keyboardAccessoryController?.setAIAgentOverlayActive(aiAgentOverlayActive)
            }
        }
        /// The AI Agent sidebar is open beside this terminal (touch platforms).
        private(set) var aiAgentSidebarOpen = false
        /// Whether the theme picker overlay is visible over this terminal's tab.
        var themePickerOverlayActive: Bool = false

        // MARK: Input Mode Indicator
        #if !targetEnvironment(macCatalyst)
        private var inputModeOverlayHost: UIHostingController<InputModeOverlayView>?
        private var inputModeDismissTask: Task<Void, Never>?
        private var inputModeObserver: NSObjectProtocol?
        private var lastInputModePrimaryLanguage: String?
        var hasHardwareInputSourceSwitchAvailable = false
        /// Suppress the indicator until the user actively switches input methods.
        /// Prevents showing on first responder gain, tab creation, or app launch.
        private var inputModeChangeCount: Int = 0
        #endif

        // MARK: Mouse Interaction Overlay
        private var mouseInteractionOverlayHost: UIHostingController<InputModeOverlayView>?
        private var mouseInteractionOverlayDismissTask: Task<Void, Never>?
        /// Lifts the toast out of the band drawn under the toolbar and keyboard.
        private var mouseInteractionOverlayCenterY: NSLayoutConstraint?

        /// Timestamp of last space insertion for double-space-for-period detection
        private var lastSpaceInsertTime: Date?

        /// Arrows sent for a keyboard's own caret move, which the document already tracks.
        var isSendingKeyboardExtensionCaretMove = false

        /// Last URL detected by Ghostty's mouse-over-link action (set synchronously by probe)
        var lastProbedLinkURL: String?

        /// Connection configuration for this terminal session
        var connectionConfig: ConnectionConfig {
            didSet {
                refreshPanePresentationTitle(immediate: true)
                refreshImageFileAccess()
            }
        }

        /// The profile ID that created this terminal (nil for non-profile connections)
        var sourceProfileID: UUID?

        /// Absolute per-surface font size override set by keyboard shortcuts or
        /// pinch zoom. Nil means this terminal follows `FontManager`'s global
        /// font size and should adopt future global changes.
        var fontSizeOverride: Double?

        /// For trzsz terminals being restored from saved window state: the
        /// `lastConnectedAt` heartbeat captured by the previous run. Read
        /// once by `TrzszSession.attemptResume` to drive the "still within
        /// the server's 24h AliveTimeout" deadline; remains available so a
        /// re-serialization before the resume completes can re-emit it.
        var restoredTrzszLastConnectedAt: Date?

        /// Set on a restored gateway terminal whose saved leaf had
        /// `wasTmuxGateway == true`. When this terminal's tssh session resumes
        /// the live pty (`.running` + `wasResumed`), the app calls
        /// `ghostty_surface_tmux_resume` to re-enter tmux control mode. Kept true
        /// while resume is pending so autosave can still identify the gateway;
        /// cleared on successful reconcile or resume abort. See
        /// `maybeResumeTmuxControlMode`.
        var restoredWasTmuxGateway: Bool = false

        var localMultiplexerTrackingRevision: UInt64 = 0
        var localMultiplexerAttachment: LocalMultiplexerAttachment?
        var restoredLocalMultiplexerAttachment: LocalMultiplexerAttachment?
        /// The zmx client a local Exposé switch replaced, whose binary and
        /// environment the next switch reuses before the tracker sees the new one.
        var localZmxClientTemplate: LocalMultiplexerAttachment?
        // Remains set for this fresh PTY so late layout callbacks cannot replay
        // stale multiplexer ANSI after the new client has already attached.
        var skipLocalMultiplexerScrollback = false
        var localMultiplexerRecoveryTask: Task<Void, Never>?

        /// True once `ghostty_surface_tmux_resume` has been fired for this
        /// restored gateway, so the resume + watchdog are armed at most once.
        var tmuxResumeRequested: Bool = false

        /// User asked to cancel tmux restore before the resumed pty was ready.
        /// Kept separate from `restoredWasTmuxGateway`: the gateway must still
        /// enter tmux-resume handling once the surface is ready so the core can
        /// abort control mode cleanly instead of dumping raw control bytes.
        var tmuxResumeCancelRequested: Bool = false

        /// Watchdog armed when a restored gateway requests a tmux resume. If no
        /// reconcile arrives before it fires (tmux died / session expired / the
        /// reattached pty is at a bare shell), it aborts the resume and removes
        /// the still-awaiting placeholder tabs. Cancelled by the first reconcile
        /// in `applyTmuxReconcile`.
        var tmuxResumeWatchdog: Task<Void, Never>?

        /// Keeps restored tssh output behind the scrollback gate until Ghostty
        /// has actually created its tmux viewer. The hidden gateway's saved ANSI
        /// replay is skipped; projected panes are rebuilt from tmux. Without
        /// this handshake, a fast roaming reattach can
        /// feed raw `%output` records to the ordinary shell parser before the
        /// asynchronous resume mailbox message is consumed.
        var tmuxResumeGateReleaseScheduled = false
        var tmuxResumeGateReleaseTask: Task<Void, Never>?

        /// Whether the local shell has an active long-running task (helix, vim, sftp, scp, ping)
        var hasActiveLocalTask: Bool = false

        // Callback for when SSH authentication is required (auth failure)
        var onAuthenticationRequired: (@MainActor @Sendable (SSHConfig) -> Void)?
        
        // Callback for SSH host key validation
        var onHostKeyValidationRequired: (@MainActor @Sendable (HostKeyValidationRequest, Ghostty.TerminalView) async -> HostKeyValidationResult)?

        // Callback for keyboard-interactive (RFC 4256) SSH challenges. Returns one
        // response per prompt, or nil if the user cancelled.
        var onKeyboardInteractiveChallengeRequired: (@MainActor @Sendable (KeyboardInteractiveChallenge, Ghostty.TerminalView) async -> [String]?)?

        // Callback for SSH agent approval requests
        var onAgentApprovalRequired: (@MainActor @Sendable (SSHAgentApprovalRequest) -> Void)?

        // Callback for forwarded GPG-agent PKSIGN approval requests.
        // Parallel to onAgentApprovalRequired; the GPG path doesn't
        // share its queue with the SSH path because the request
        // shapes (one carries a hash + algo + keygrip preview) and the
        // dismiss messages differ.
        var onGPGAgentApprovalRequired: (@MainActor @Sendable (GPGAgentApprovalRequest) -> Void)?

        /// Companion withdraw callback fired when the session decides
        /// a previously-surfaced GPG approval is no longer wanted
        /// (e.g. the underlying connection tore down). MainView
        /// removes the matching queued entry by id.
        var onGPGAgentApprovalWithdrawn: (@MainActor @Sendable (UUID) -> Void)?

        // Credential requests from `rootshell-askpass` on the remote, and their withdrawal.
        var onAskpassRequired: (@MainActor @Sendable (RemoteAskpassRequest) -> Void)?
        var onAskpassWithdrawn: (@MainActor @Sendable (UUID) -> Void)?

        // Connection health for SSH sessions.
        // Mutate via `applyConnectionHealth(_:)` so writes are equality-guarded
        // and suppressed while the app is backgrounded; the cached value is
        // released to `state` by `replayCachedSessionStateOnForeground()`.
        var connectionHealth: ConnectionHealth? {
            get { state.connectionHealth }
            set { state.connectionHealth = newValue }
        }

        /// Listening TCP ports discovered on the host behind this pane.
        /// Updated only by `RemotePortMonitor` while the pane is visible.
        var remotePorts: [RemotePort] {
            get { state.remotePorts }
            set { state.remotePorts = newValue }
        }

        /// Owns the scan loop; created when the session becomes ready.
        var remotePortMonitor: RemotePortMonitor?

        /// Owns the loopback forwards started from the status pill. Created
        /// lazily because it captures this view.
        private var cachedRemotePortForwarder: RemotePortForwarder?
        var remotePortForwarder: RemotePortForwarder {
            if let cachedRemotePortForwarder { return cachedRemotePortForwarder }
            let forwarder = RemotePortForwarder(terminal: self)
            cachedRemotePortForwarder = forwarder
            return forwarder
        }

        /// Most recent connection-health value observed from the SSH session.
        var sessionProvidedConnectionHealth: ConnectionHealth? {
            get { state.sessionProvidedConnectionHealth }
            set { state.sessionProvidedConnectionHealth = newValue }
        }

        // Attachment upload state
        var activeUploader: AttachmentUploader?
        /// A herdr-core `terminal.put` upload; it has no AttachmentUploader.
        var herdrCoreUploadTask: Task<Void, Never>?
        /// Files sent to a Rex terminal, which types their paths itself.
        var rexUploadTask: Task<Void, Never>?

        // Multiplexer session discovery state (tmux + zellij)
        var discoveredSessions: [MultiplexerSession]? {
            get { state.discoveredSessions }
            set { state.discoveredSessions = newValue }
        }

        /// While an in-window overlay (tab exposé) is presented it takes keys
        /// here instead of stealing first responder, so the software keyboard
        /// and grid stay put. Fed from both `processKeyPress` and the dedicated
        /// UIKeyCommand handlers (arrows/Return/Tab/Escape). Return true to consume.
        var presentedOverlayKeyHandler: ((OverlayKeyEvent) -> Bool)?
        var discoveredSessionTypes: Set<MultiplexerType> {
            get { state.discoveredSessionTypes }
            set { state.discoveredSessionTypes = newValue }
        }
        /// True while the picker was raised by the user (menu/keybind) rather than
        /// by connect-time discovery. Manual runs present the card up front and
        /// keep it to report why there are no rows.
        var sessionDiscoveryIsManual: Bool {
            get { state.sessionDiscoveryIsManual }
            set { state.sessionDiscoveryIsManual = newValue }
        }
        /// Why a manual card has no rows. Nil once rows arrive.
        var sessionDiscoveryPlaceholder: SessionDiscoveryPlaceholder? {
            get { state.sessionDiscoveryPlaceholder }
            set { state.sessionDiscoveryPlaceholder = newValue }
        }
        var discoveredMultiplexerSwipeBindings: MultiplexerSwipeBindings {
            get { state.discoveredMultiplexerSwipeBindings }
            set { state.discoveredMultiplexerSwipeBindings = newValue }
        }
        var hasUserTyped: Bool {
            get { state.hasUserTyped }
            set { state.hasUserTyped = newValue }
        }
        var sessionSelectionIndex: Int {
            get { state.sessionSelectionIndex }
            set { state.sessionSelectionIndex = newValue }
        }
        var tmuxDiscoveryAttachMode: TmuxAutoMode {
            get { state.tmuxDiscoveryAttachMode }
            set { state.tmuxDiscoveryAttachMode = newValue }
        }
        var herdrDiscoveryAttachMode: HerdrAutoMode {
            get { state.herdrDiscoveryAttachMode }
            set { state.herdrDiscoveryAttachMode = newValue }
        }
        var sessionDiscoveryTask: Task<Void, Never>?

        // MARK: Restoration State

        /// Current restoration state (for restored sessions)
        var restorationState: RestorationState {
            get { state.restorationState }
            set { state.restorationState = newValue }
        }

        /// Whether the current overlay is from a live disconnection (vs state restoration)
        var isLiveDisconnectionOverlay: Bool {
            get { state.isLiveDisconnectionOverlay }
            set { state.isLiveDisconnectionOverlay = newValue }
        }

        /// Whether this terminal shows a reconnection overlay
        var showsReconnectionOverlay: Bool {
            state.showsReconnectionOverlay
        }

        var reconnectionManager: ReconnectionManager? {
            sessionController?.reconnectionManager
        }

        // Flag to gate launch command / tmux auto-connect per connection (reset on reconnect)
        var hasSentLaunchCommand: Bool = false

        // Flag to indicate this terminal should become first responder when ready
        var shouldBecomeFirstResponderWhenReady: Bool = false

        // `isLogicallyFocused` (logically focused in the split tree) is
        // inherited from SplitPaneView.

        // Slave FD for writing session output to Ghostty
        var slaveFd: Int32 {
            get { surfaceController.slaveFd }
            set { surfaceController.slaveFd = newValue }
        }

        // Response pipe read FD for reading terminal responses from Ghostty (e.g., cursor position queries)
        var responseFd: Int32 {
            get { surfaceController.responseFd }
            set { surfaceController.responseFd = newValue }
        }

        var responseReceiptTracker: TerminalResponseReceiptTracker? {
            surfaceController.responseReceiptTracker
        }

        /// This gateway's owner-surface key (`Int(bitPattern:)`), used to key the
        /// tmux debug byte counters so simultaneous gateways don't share counts.
        /// 0 = none.
        nonisolated(unsafe) var tmuxGatewayOwnerKey: Int = 0

        // Serial queue for PTY master / Ghostty response-pipe reads.
        // `.userInteractive` keeps encoded keystrokes and terminal query replies
        // on P-cores with minimal scheduling latency.
        let readQueue = DispatchQueue(label: "com.rootshell.pty.read", qos: .userInteractive)

        /// Owns the terminal output byte path: buffered writes, scrollback
        /// restore gating, and mouse-capture coalescing.
        let outputPipeline = TerminalOutputPipeline()
        var lastProgramURLRequestTime: TimeInterval = 0

        /// Compatibility accessors for existing persistence/tmux call sites.
        var bufferedWriter: TerminalBufferedPipeWriter { outputPipeline.bufferedWriter }
        var scrollbackRestoreOutputGate: TerminalScrollbackRestoreOutputGate { outputPipeline.scrollbackRestoreOutputGate }

        // MARK: Size Change Tracking

        static let logFrequentLayout = ProcessInfo.processInfo.environment["GHOSTTY_LOG_FREQUENT_LAYOUT"] == "1"

        /// Suppresses PTY size updates during background transitions to prevent spurious
        /// SIGWINCH signals that corrupt cursor position. Set to true when entering background,
        /// cleared when returning to foreground.
        var suppressPTYSizeUpdates: Bool {
            get { surfaceController.sizeUpdatesSuppressed }
            set { surfaceController.setSizeUpdatesSuppressed(newValue) }
        }

        /// Force next sizeDidChange to process even if dimensions appear unchanged.
        /// Used when UI layout changes (tab bar toggle, titlebar tabs, AI sidebar) may not
        /// trigger normal UIKit layout invalidation.
        func invalidateCachedSize() {
            surfaceController.invalidateCachedSize()
        }

        // MARK: Constants

        /// Common terminal escape sequences used for progress indicators and cursor control
        nonisolated enum TerminalSequence {
            // OSC 9;4 Progress Indicator States
            static let progressPulsing = "\u{1B}]9;4;3\u{07}"   // Indeterminate/pulsing
            static let progressError = "\u{1B}]9;4;2\u{07}"     // Error state (red)
            static let progressClear = "\u{1B}]9;4;0\u{07}"     // Clear progress

            // Synchronized Output (DECSYNC)
            static let syncOutputStart = "\u{1B}[?2026h"
            static let syncOutputEnd = "\u{1B}[?2026l"

            // Cursor and Line Control
            static let clearLine = "\r\u{1B}[K"                  // CR + clear to EOL

            // Arrow Key Sequences
            static let arrowUp = "\u{1B}[A"
            static let arrowDown = "\u{1B}[B"
            static let arrowRight = "\u{1B}[C"
            static let arrowLeft = "\u{1B}[D"

            // Navigation Keys
            static let home = "\u{1B}[H"
            static let end = "\u{1B}[F"
            static let pageUp = "\u{1B}[5~"
            static let pageDown = "\u{1B}[6~"
            static let deleteForward = "\u{1B}[3~"
            static let backTab = "\u{1B}[Z"

            // Control Characters
            static let escape = "\u{1B}"
            static let tab = "\t"
            static let backspace = "\u{7F}"
            static let carriageReturn = "\r"
        }

        /// Whether a pointer is over this view. Tracked on iPad too: Command
        /// only re-checks the link under a pointer that is really here.
        var isMouseInsideView: Bool = false

        #if targetEnvironment(macCatalyst)
        // MARK: Cursor Management (Mac Catalyst)

        /// Current cursor to display when mouse is over this view
        var currentCursor: NSCursor = .iBeam

        /// Cursor registration token while hovered (Mac Catalyst only)
        var cursorToken: UUID?

        func clearCursorRegistration() {
            if let cursorToken {
                CatalystCursorCoordinator.shared.unregister(cursorToken)
                self.cursorToken = nil
            }
            isMouseInsideView = false
        }
        #else
        /// Pointer interaction used for iPad mouse/trackpad cursor shape.
        private var pointerInteraction: UIPointerInteraction?
        #endif

        /// Dictation auto-corrections: spoken phrases → terminal characters
        private static let dictationReplacements: [(phrase: String, replacement: String)] = [
            ("shell pipe", "|"),
            ("shell tick", "`"),
            ("shell greater", ">"),
            ("shell less", "<"),
        ]

        /// Replace dictation phrases like "shell pipe" with their terminal characters.
        func applyDictationReplacements(_ text: String) -> String {
            var result = text
            for (phrase, replacement) in Self.dictationReplacements {
                while let range = result.range(of: phrase, options: .caseInsensitive) {
                    result.replaceSubrange(range, with: replacement)
                }
            }
            return result
        }

        // MARK: Input State

        // Selection state
        var isSelecting = false {
            didSet { if isSelecting { cancelHerdrReturnToLive() } }
        }
        var selectionStartPoint: CGPoint?

        /// The wrapper currently hosting this terminal. `SplitTreeHostingView.attach`
        /// reuses it instead of building a second wrapper around the same terminal:
        /// each wrapper reparents the terminal and activates Auto Layout constraints
        /// against its own documentView, so two of them leave cross-hierarchy
        /// constraints behind and fight over the view on every layout pass. Declared
        /// outside the Catalyst gate below — the wrapper exists on every platform.
        weak var enclosingTerminalScrollView: Ghostty.TerminalScrollView?

        /// Pan gesture for text selection on iOS/iPadOS (movement-based, not long press)
        var selectionPanGesture: UIPanGestureRecognizer?
        /// Delayed double-tap action so a third tap can cancel it.
        var pendingDoubleTapActionTask: Task<Void, Never>?
        /// Timer for 0.15s delay to distinguish tap from selection drag
        var selectionDelayTimer: Timer?
        /// Whether we're waiting for the delay to start selection
        var isSelectionDelayPending = false
        /// Suppress single-finger selection while multi-touch is active.
        var suppressSelectionUntilTouchEnd = false
        /// Tracks whether the current selection started from a pan gesture.
        var selectionStartedFromPan = false
        /// Edit menu for programmatic presentation after text selection (transient — created on demand)
        var editMenuInteraction: UIEditMenuInteraction?
        /// Whether the current edit menu presentation should show the full context menu
        var isFullContextMenuPresentation: Bool = false
        /// What the menu a selection opened keeps clear of. Nil when no menu
        /// belongs to the selection, so nothing has to move or close with it.
        var selectionMenuTarget: CGRect? {
            didSet { updateSelectionContentInterest() }
        }
        #if targetEnvironment(macCatalyst)
        /// Invisible anchor whose button menu stands in for the edit menu on Mac.
        var touchMenuAnchorButton: UIButton?
        #endif
        /// Long-press gesture for text selection in scroll mode
        var selectionLongPressGesture: UILongPressGestureRecognizer?
        let navigationGestures = TerminalNavigationGestures()
        var swipeStartAreas: [ObjectIdentifier: TerminalSwipeArea] = [:]
        /// A swipe whose action runs once, when the finger lifts past the point that commits.
        var actionSwipe: (direction: SwipeDirection, isArmed: Bool)?
        /// Physical direction chosen when the current app-tab pan began.
        var activeAppTabSwipeDirection: SwipeDirection?
        /// True when MainView accepted the current direct-finger app-tab pan.
        var activeAppTabSwipeAccepted: Bool = false
        /// Single-finger pan gesture for scrolling during mouse capture + scroll mode
        var captureScrollPanGesture: UIPanGestureRecognizer?
        /// Long press gesture for mouse click during mouse capture + scroll mode
        var captureLongPressGesture: UILongPressGestureRecognizer?
        #if !targetEnvironment(macCatalyst)
        /// Set while trackpad cursor mode is on for this terminal.
        var trackpadCursor: TrackpadCursorController?
        #endif
        /// Start point for a direct-finger short tap in mouse capture + scroll mode.
        var captureTapStartPoint: CGPoint?
        /// Touch timestamp for the capture-mode tap candidate.
        var captureTapStartTimestamp: TimeInterval = 0
        /// Whether the current capture-mode tap candidate has moved too far to be a tap.
        var captureTapInvalidated = false
        /// Whether this tap candidate only exists to stop capture-mode momentum.
        var captureTapSuppressedForMomentum = false
        /// Weak reference to enclosing scroll view that owns native scrollback/scrollbar state.
        weak var enclosingScrollView: UIScrollView?

        // Selection handle state
        var selectionStartHandle: SelectionHandleView?
        var selectionEndHandle: SelectionHandleView?
        var selectionHandlesVisible: Bool = false {
            didSet { updateSelectionContentInterest() }
        }
        private var holdsSelectionContentInterest = false
        /// Whether the current selection was initiated via touch gesture (pan or long-press).
        /// Prevents handles from appearing for keyboard/programmatic selections on tab switch.
        var selectionWasTouchInitiated: Bool = false
        /// A font pinch is under way, which keeps the handles away until it ends.
        var isPinchingFont = false
        /// Coalesces deferred selection-handle visibility refreshes.
        var selectionHandleSyncPending: Bool = false
        /// Which handle is currently being dragged
        var activeHandleDrag: Ghostty.SelectionHandlePosition?
        /// Magnifier shown during touch selection and selection-handle drags.
        var selectionMagnifierView: SelectionMagnifierView?
        /// System loupe used when the iOS/iPadOS native-loupe preference is enabled.
        var selectionLoupe: SelectionLoupe?
        /// Last touch point used to position and refresh the magnifier.
        var selectionMagnifierPoint: CGPoint?
        /// The original hold owns the click; the loupe's second finger never moves it.
        weak var loupeLongPressGesture: UILongPressGestureRecognizer?
        enum LoupeSecondaryClick {
            case mouse, contextMenu, cancelled
        }
        var loupeSecondaryClick: LoupeSecondaryClick?
        /// Last cell position during drag (for haptic on cell boundary crossing)
        var lastDragCell: (col: Int, row: Int)?
        #if !os(visionOS)
        /// Haptic generator for cell boundary crossings during handle drag
        lazy var selectionFeedbackGenerator = UISelectionFeedbackGenerator()
        #endif

        var fontPinch = TerminalFontPinch()
        /// Hosting controller for the dimension overlay SwiftUI view
        var dimensionOverlayHost: UIHostingController<DimensionOverlayView>?
        var dimensionOverlayCenterY: NSLayoutConstraint?
        /// Auto-hide timer for the dimension overlay
        var dimensionOverlayHideTask: Task<Void, Never>?

        /// Whether touch scroll mode is enabled (single finger scrolls, long press selects)
        var isTouchScrollMode: Bool {
            #if targetEnvironment(macCatalyst)
            // A Mac drag-selects with the pointer, so fingers always scroll.
            true
            #else
            SettingsStore.shared.value(Settings.Gestures.scrollMode)
            #endif
        }

        /// Tracks whether the last context menu trigger was from a finger (vs mouse/trackpad)
        var lastContextMenuTriggerWasFinger: Bool = false
        /// Tracks whether the last context menu trigger was the Apple Pencil.
        /// A captured pencil hold is a left-drag, so the context-menu right-press
        /// branch must not fire for it.
        var lastContextMenuTriggerWasPencil: Bool = false
        /// Whether a captured Apple Pencil contact currently owns a mouse drag.
        /// Mirrors fingerDragActive so Moved/Ended/Cancelled route consistently
        /// even if the capture state flips mid-touch.
        var pencilPointerDragActive = false
        /// Last pencil contact location, for barrel-tap right-clicks on
        /// non-hover-capable hardware.
        var lastPencilLocation: CGPoint?
        var lastPencilLocationTimestamp: TimeInterval = 0
        /// The view that saw the most recent pencil contact, process-wide.
        /// UIKit delivers a barrel tap to every visible UIPencilInteraction,
        /// so without hover data only the last-touched pane may respond.
        static weak var lastPencilContactView: TerminalView?
        /// Tracks whether the last pointer event was a secondary (right) click.
        /// Set in hitTest (before gesture recognizers) so context menu delegate can distinguish.
        var lastPointerEventWasSecondaryClick: Bool = false

        // Context menu for copy/paste/split/etc
        var contextMenuInteraction: UIContextMenuInteraction?

        /// Hosting controller for the HDR brightness-boost HUD. Cross-platform
        /// (iOS/iPadOS/Catalyst/visionOS) — unlike the dimension overlay, the
        /// brightness HUD is reachable on Catalyst via the hardware keybind.
        var brightnessHUDHost: UIHostingController<BrightnessBoostHUDView>?
        /// Follows the pane's visible height so the HUD stays above the toolbar and keyboard.
        var brightnessHUDBottomConstraint: NSLayoutConstraint?
        /// Auto-hide timer for the brightness HUD.
        var brightnessHUDHideTask: Task<Void, Never>?

        #if !targetEnvironment(macCatalyst)
        /// Pan gesture for right-click drag on iPad (bypasses UIContextMenuInteraction touch issues)
        var rightClickPanGesture: UIPanGestureRecognizer?
        /// Delegate that excludes mouse/trackpad touches from the tap gestures
        var touchOnlyTapDelegate: TouchOnlyGestureDelegate?
        /// Where a primary pointer press began, to tell a click from a drag.
        var pointerClickStartPoint: CGPoint?
        #endif

        // Mouse/trackpad state
        var mousePressed = false
        /// Set when handleMouseDown opened a Cmd-clicked link itself and sent
        /// libghostty no press, so the matching release must not reach it
        /// either: Ghostty opens links on release and would open it again.
        var mouseReleaseSuppressedForLink = false
        /// Whether Ghostty holds a Command key press sent for link hover, so
        /// its release goes out exactly once.
        var linkHoverCommandKeySent = false
        var selectionMouseDragActive = false {
            didSet { if selectionMouseDragActive { cancelHerdrReturnToLive() } }
        }
        var herdrFallbackScroll = HerdrFallbackScroll()

        /// Last known mouse position for discrete scroll wheel events (Mac Catalyst)
        var lastMousePosition: CGPoint?

        // Keyboard/input state is owned by TerminalInputController. These
        // accessors keep the existing input and gesture code compiling while
        // input behavior is separated from the UIView identity.
        var keyRepeatManager: TerminalKeyRepeatManager { inputController.keyRepeatManager }
        var modTapInterceptor: Ghostty.ModTapInterceptor { inputController.modTapInterceptor }
        var virtualModTapModifier: ModTapModifier? {
            get { inputController.virtualModTapModifier }
            set { inputController.virtualModTapModifier = newValue }
        }
        var userWantsCapsLock: Bool {
            get { inputController.userWantsCapsLock }
            set { inputController.userWantsCapsLock = newValue }
        }

        // Preferred hardware-keyboard input source (e.g. "zh-Hans-pinyin").
        // When non-nil, textInputMode resolves to the matching UITextInputMode so the
        // system nudges the hardware input source. Set via Command-tap mod-tap rules.
        var preferredInputLanguage: String?
        // 1pt hidden text field that absorbs first-responder during the resign/become
        // swap so the keyboard window and candidate strip stay alive.
        var inputLanguageSwapParkingField: UITextField?
        #if !targetEnvironment(macCatalyst)
        var isPreservingResponderAcrossSceneDeactivation = false
        #endif

        // Flag to prevent double-processing of OPTION+key on Catalyst
        // When pressesBegan handles OPTION+key, insertText may also be called with composed char
        var didHandleOptionKey: Bool {
            get { inputController.didHandleOptionKey }
            set { inputController.didHandleOptionKey = newValue }
        }

        // Flag to prevent double-processing of digit keys when session picker overlay is visible.
        // processKeyPress handles the digit, but insertText may also fire with the same char.
        var didHandleSessionPickerKey: Bool {
            get { inputController.didHandleSessionPickerKey }
            set { inputController.didHandleSessionPickerKey = newValue }
        }

        // Track which physical Option key is currently held (for insertText on Catalyst
        // and for left/right Option-as-Alt resolution)
        var heldOptionSide: HeldOptionSide {
            get { inputController.heldOptionSide }
            set { inputController.heldOptionSide = newValue }
        }

        // Track which physical Control key is currently held so iPad right-Option
        // AltGr reporting can be normalized without breaking real Ctrl+Option chords.
        var heldControlSide: HeldControlSide {
            get { inputController.heldControlSide }
            set { inputController.heldControlSide = newValue }
        }

        // Track modifiers used at press time for special keys routed through Ghostty,
        // so release events use the same modifiers (avoids mismatched key event pairs).
        var specialKeyPressModifiers: [UIKeyboardHIDUsage: UIKeyModifierFlags] {
            get { inputController.specialKeyPressModifiers }
            set { inputController.specialKeyPressModifiers = newValue }
        }

        // Keys whose UIKeyCommand press triggered a one-shot overlay action.
        // Repeat invocations are swallowed until the key is released.
        var keysConsumedByOverlayAction: Set<UIKeyboardHIDUsage> {
            get { inputController.keysConsumedByOverlayAction }
            set { inputController.keysConsumedByOverlayAction = newValue }
        }

        /// Currently held hardware keyboard modifiers (tracked for mouse event modifier state).
        var heldHardwareModifiers: Ghostty.Input.Mods {
            get { inputController.heldHardwareModifiers }
            set {
                inputController.heldHardwareModifiers = newValue
                #if !targetEnvironment(macCatalyst)
                // iPad hover reads this value, so every writer also reports
                // Command here. Catalyst reads live event flags instead.
                syncLinkHoverCommandKey(mods: newValue)
                #endif
            }
        }

        // GCKeyboard modifier state can remain stale across app/window deactivation
        // when the system swallows modifier key-up events (for example Cmd+H on Catalyst
        // or app-switching shortcuts on iPad). After focus loss we distrust GCKeyboard-
        // only modifier recovery until we observe fresh corroborating input again.
        var isGCKeyboardModifierStateTrusted: Bool {
            get { inputController.isGCKeyboardModifierStateTrusted }
            set { inputController.isGCKeyboardModifierStateTrusted = newValue }
        }

        // UITextInput state (dictation / IME composition)
        var markedTextString: String?
        var markedTextSelectedRange: NSRange = NSRange(location: NSNotFound, length: 0)
        var markedTextStyle: [NSAttributedString.Key: Any]?
        var koreanCompositionModel = TerminalKoreanCompositionModel()
        var inputDelegate: (any UITextInputDelegate)? {
            willSet {
                if inputDelegate !== newValue { finishHardwareTextChange() }
            }
        }
        lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)

        /// Tracks what iOS thinks the editable text contains, so UITextInput
        /// position/range queries return correct values during dictation.
        var correctionContext = TerminalCorrectionContext()
        var touchPredictionContext = TerminalTouchKeyboardModel.PredictionContext()
        var touchKeyboardInputDepth = 0
        // UIKit may select a committed word before inserting its completion.
        // This is a local selection, never a remote cursor movement.
        var writingAssistanceSelection: TerminalTextRange?
        /// A keyboard extension's selection ending at the caret, kept for the next delete or insert only.
        var keyboardExtensionSelection: TerminalTextRange?
        var documentBuffer: String { correctionContext.document }
        var writingAssistanceMode = TerminalWritingAssistanceMode.off
        var writingAssistanceSource: String?
        var lastWritingAssistanceInputMode: UITextInputMode?
        var writingAssistanceRequeryPending = false
        #if targetEnvironment(macCatalyst)
        var pendingHardwareTextChange: DispatchWorkItem?
        #endif
        /// A document notification skipped under the secure-draw latch;
        /// replayed on didBecomeActive.
        var writingAssistanceRequeryDeferred = false
        var writingAssistanceNeedsTraitReload = false
        var writingAssistanceTraitReloadPending = false
        var lastHardwareTextInputTime: TimeInterval?
        var writingAssistanceSize: CGSize?

        /// Dictation authority lives in `correctionContext.dictation`. These
        /// only track UIKit's explicit signals and the settle liveness deadline.
        var pendingDictationPlaceholderTokens = Set<String>()
        var dictationDeliveryDepth = 0
        /// The sequence prefix a one-shot keyboard is waiting out, by the
        /// tracker's generation, so its expiry finishes only that keyboard.
        var oneShotKeyboardPrefixGeneration: UInt64?
        /// The last combo’s paste is pending or was rejected. Stop subsequent steps.
        var pasteIsLate = false
        /// A custom-key combo is running, so what its shortcut types joins the sequence's queue.
        var isSendingKeyCombo = false
        var dictationSettleDeadline: TimeInterval?
        /// On-device dictation output held behind a delayed Return, in order.
        var dictationPending: [(submit: Bool, work: @MainActor (Ghostty.TerminalView) -> Void)] = []
        var dictationDrainTask: Task<Void, Never>?
        var dictationLastTextAt: ContinuousClock.Instant?
        var dictationDelivering = false
        /// How much of `userInputGeneration` was dictation's own input.
        var dictationOwnInput: UInt64 = 0

        /// See TerminalView+ImageFiles.swift. What the surface was last told;
        /// nil for a new surface.
        var appliedImageFileAccess: Bool?
        /// The local shell has handed this pane to ssh, mosh or tssh, and
        /// whether one has ever printed here.
        var hostsRemoteSession = false
        var hasShownRemoteOutput = false

        /// Typing prediction state; see TerminalView+TypingPrediction.swift.
        var typingPredictionMode: ghostty_prediction_mode_e = GHOSTTY_PREDICTION_OFF
        var typingPredictionSurface: ghostty_surface_t?
        var typingPredictionSource: TypingPredictionSource = .none
        var typingPredictionGatewayProbe: SSHPredictionAckProbe?
        var typingPredictionHeartbeat: TSSHPredictionReceipts?
        /// When input last asked for a receipt, and the newest input whose
        /// echo is known to be in (CLOCK_UPTIME_RAW).
        var typingPredictionReceiptWantedAt: UInt64 = 0
        var typingPredictionEchoedBefore: UInt64 = 0
        /// The SSH session whose server ignored keepalives; it uses timing.
        weak var typingPredictionAckFailedSession: CitadelSSHSession?
        /// Bumped per probe so a replaced probe's late callbacks are ignored.
        var typingPredictionAckGeneration: UInt64 = 0
        /// The latency cutoff this surface was last given, in milliseconds.
        var typingPredictionCutoff: Int?
        /// The underline choice this surface was last given.
        var typingPredictionUnderline: Bool?

        /// Long-press spacebar trackpad state. iOS reports drag offsets via
        /// `updateFloatingCursor(at:)`; we bucket them into whole-cell steps and
        /// emit arrow keys for each cell crossed.
        var floatingCursorStartPoint: CGPoint?
        var floatingCursorCumulativeCol: Int = 0
        var floatingCursorCumulativeRow: Int = 0
        /// Cursor Speed, read once per drag.
        var floatingCursorSpeedScale: CGFloat = 1

        /// Notifies iOS's text input system that our document changed externally.
        /// UIKit brackets insertText/deleteBackward/replace itself. Mac hardware
        /// edits share one pair of notifications per burst.
        func notifyInputDelegateOfExternalChange(_ mutation: () -> Void) {
            finishHardwareTextChange()
            // The keyboard redraws in response, which lands in the lock
            // snapshot (FrontBoard 0x2BAD45EC). Replay once unlocked.
            guard !Ghostty.isSecureDrawProhibitedAtomic else {
                mutation()
                writingAssistanceRequeryDeferred = true
                return
            }
            inputDelegate?.textWillChange(self)
            inputDelegate?.selectionWillChange(self)
            mutation()
            inputDelegate?.selectionDidChange(self)
            inputDelegate?.textDidChange(self)
        }

        // Title change debouncing (like macOS implementation)
        var titleChangeTimer: Timer? {
            get { state.titleChangeTimer }
            set { state.titleChangeTimer = newValue }
        }
        /// Latest title waiting out the quiet interval, and when it ends.
        var pendingTitleChange: String? {
            get { state.pendingTitleChange }
            set { state.pendingTitleChange = newValue }
        }
        var titleChangeDeadline: TimeInterval {
            get { state.titleChangeDeadline }
            set { state.titleChangeDeadline = newValue }
        }
        static let titleChangeQuietInterval: TimeInterval = 0.075

        // Renders the connect-time spinner / OSC 9;4 progress indicator. Owns
        // the SpinnerAnimator; the per-session-type onStateChange blocks drive
        // it. Assigned in `init` (needs `self` as host), so implicitly unwrapped.
        // See ConnectionProgressPresenter.
        private(set) var connectionProgress: ConnectionProgressPresenter!

        // Failure animator for connection errors
        var failureAnimator: FailureAnimator?

        /// Whether scrollback restore is deferred until after connection animation completes
        var pendingScrollbackRestore: Bool = false

        /// Whether scrollback restore is deferred until layoutSubviews provides correct dimensions
        var pendingScrollbackRestoreForLayout: Bool = false

        /// Mode-restoration trailer captured when an embedded trzsz session reaches
        /// `.running` *before* the layout-deferred scrollback restore has run. The
        /// pending layout-deferred restore consumes this on its way through so the
        /// trailer is appended atomically to the saved scrollback (inside the
        /// gate, before buffered live output is released). Avoids the race where
        /// the trailer would otherwise be written direct to the buffered writer
        /// ahead of the saved scrollback while the gate is still buffering inline
        /// spinner frames + ESC[J cleanup.
        var pendingResumeTrailer: Data?

        /// Set true by the layout-deferred restore path for shellLaunchedTrzsz
        /// restorations where the embedded trzsz session has not yet reached
        /// `.running`. The restore writes saved scrollback to bufferedWriter but
        /// keeps the gate open so subsequent server output (attach response,
        /// resize-jiggle redraw, spinner frames) is buffered. Cleared by
        /// `applyResumeTrailer` once it writes the trailer and finishes the gate
        /// — together making the byte stream
        ///     saved-scrollback → trailer → buffered-server-output → live
        /// even when layout fires before `.running`.
        var scrollbackWrittenAwaitingTrailer: Bool = false

        #if targetEnvironment(macCatalyst)
        // Keep until Ghostty has parsed the replay, in case of another close.
        var reopenedScrollback: Data?
        #endif

        /// Never replace a known-good save with the empty/spinner surface
        /// while its restoration bytes are still being replayed. Holds the
        /// pipe (see `TerminalBufferedPipeWriter.PipePosition`) whose replay
        /// Ghostty has not finished parsing, so the guard ends with that
        /// surface and is otherwise released only by reaching the last byte.
        var scrollbackRestoreReplayPipe: UInt64?
        var scrollbackRestoreReplayGeneration: UInt64 = 0

        var canPersistTerminalContents: Bool {
            restorationState == .none
                && !pendingScrollbackRestore
                && !pendingScrollbackRestoreForLayout
                && !scrollbackWrittenAwaitingTrailer
                && scrollbackRestoreReplayPipe != outputPipeline.bufferedWriter.pipePosition.pipe
        }

        /// What a save may write now, or nil if the surface must not be
        /// saved. A tssh surface shows connection progress until Ghostty has
        /// parsed the remote program's first write, so its save waits for
        /// that write to be in the pipe and carries where it ended.
        var persistableTerminalContents: TerminalPersistedContents? {
            guard canPersistTerminalContents else { return nil }
            let pipe = outputPipeline.bufferedWriter.pipePosition.pipe
            let state = outputPipeline.remoteOutput.saveState(pipe: pipe)
            guard persistsTerminalRestorationSnapshot else {
                return TerminalPersistedContents(session: state.session, snapshotParseTarget: nil)
            }
            guard let parseTarget = state.parseTarget else { return nil }
            return TerminalPersistedContents(session: state.session, snapshotParseTarget: parseTarget)
        }

        /// Set true when the embedded trzsz session reaches `.running` and
        /// `applyResumeTrailer` has fired. The layout-deferred restore path
        /// uses this to decide whether to keep the gate open: if `.running` has
        /// already happened (and either deposited the trailer in
        /// `pendingResumeTrailer` or finished without one for fresh sessions),
        /// the layout restore can flush the gate atomically — no need to wait.
        var embeddedTrzszReachedRunning: Bool = false

        // Scrollbar state
        /// Drawn only while the enclosing scroll view's native indicator is off.
        var scrollIndicator: UIView?
        var nativeScrollIndicatorActive = false {
            didSet {
                guard nativeScrollIndicatorActive != oldValue else { return }
                updateScrollIndicatorVisibility(animated: false, reveal: false)
            }
        }
        var scrollbarTotal: UInt64 = 0
        var scrollbarOffset: UInt64 = 0
        var scrollbarLen: UInt64 = 0
        private var scrollIndicatorHideWorkItem: DispatchWorkItem?
        private var scrollIndicatorRevealDeadline: TimeInterval = 0
        var smoothScrollOffset: CGFloat = 0 {
            didSet {
                if selectionHandlesVisible, smoothScrollOffset != oldValue { scheduleSelectionHandleSync() }
            }
        }
        var smoothScrollActive: Bool = false
        var suppressBottomInsetUpdatesForScrollRubberBand: Bool = false

        /// Observer that scrapes terminal-multiplexer scroll-mode position
        /// indicators (tmux `[N/M]`, zellij ` SCROLL: N/M `) while the user
        /// is scrolling under mouse capture. Updates scrollbarTotal/Offset/Len
        /// with multiplexer-derived values so the existing scrollbar plumbing
        /// (handleScrollbarUpdate in TerminalScrollView) drives UIScrollView's
        /// native indicator.
        var multiplexerScrollObserver: Ghostty.MultiplexerScrollIndicatorObserver?

        /// True while `multiplexerScrollObserver` is feeding multiplexer-
        /// derived values into scrollbarTotal/Offset/Len. Used by
        /// handleScrollbar to drop native (alt-screen) callbacks that would
        /// otherwise clobber the multiplexer values, and by TerminalScrollView
        /// to keep the native scroll indicator visible despite mouse capture
        /// being active.
        var multiplexerScrollActive: Bool {
            get { state.multiplexerScrollActive }
            set { state.multiplexerScrollActive = newValue }
        }

        /// Pre-tracking snapshot of native scrollbar state, captured on
        /// the first apply(sample) of a tracking session and restored on
        /// apply(nil). Without this, the post-tracking nil notification
        /// would hit `terminalView.scrollbar == nil` and TerminalScrollView's
        /// handleScrollbarUpdate would early-return, leaving the document
        /// view sized for tmux's history until the next native
        /// handleScrollbar callback (which may not arrive immediately).
        private var nativeScrollbarSnapshotTotal: UInt64?
        private var nativeScrollbarSnapshotOffset: UInt64?
        private var nativeScrollbarSnapshotLen: UInt64?
        
        /// Current scrollbar state (exposed for TerminalScrollView)
        var scrollbar: Ghostty.Action.Scrollbar? {
            // tmux control-mode panes render a viewer-owned terminal while the
            // surface's io.terminal is only a relay placeholder. Query the full
            // displayed-terminal scrollbar so total and offset come from the
            // same pane state.
            if tmuxPaneBinding != nil {
                // Without the viewer surface there is no displayed sample;
                // the cached relay scrollbar is not a substitute.
                guard let surface else { return nil }
                var scrollbar = ghostty_action_scrollbar_s()
                // This blocking query also returns false for valid empty
                // history (total <= len), not just a missing primary screen.
                guard ghostty_surface_display_scrollbar(surface, &scrollbar) else { return nil }
                return Ghostty.Action.Scrollbar(
                    total: scrollbar.total,
                    offset: scrollbar.offset,
                    len: scrollbar.len
                )
            }
            guard scrollbarTotal > 0 else { return nil }
            return Ghostty.Action.Scrollbar(
                total: scrollbarTotal,
                offset: scrollbarOffset,
                len: scrollbarLen
            )
        }
        
        /// Whether user is actively selecting text (exposed for TerminalScrollView)
        var isActivelySelecting: Bool {
            return isSelecting || activeHandleDrag != nil || selectionMouseDragActive
        }
        
        // MARK: - Hit Testing

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            // Track secondary click state during hit-testing, before gesture recognizers fire.
            // UIContextMenuInteraction's gesture recognizer recognizes instantly on secondary click
            // and calls its delegate before the view's touchesBegan, so this is the only reliable
            // place to distinguish right-click from left-click+hold.
            if let event = event {
                lastPointerEventWasSecondaryClick = event.buttonMask.contains(.secondary)
            }
            return super.hitTest(point, with: event)
        }

        // MARK: - Initialization

        var ghosttyAppRef: Ghostty.App?
        var appPtr: ghostty_app_t?
        
        init(_ app: ghostty_app_t, ghosttyApp: Ghostty.App, uuid: UUID? = nil, connectionConfig: ConnectionConfig = .local(), windowId: String) {
            self.windowId = windowId
            self.ghosttyApp = ghosttyApp
            self.ghosttyAppRef = ghosttyApp
            self.appPtr = app
            self.connectionConfig = connectionConfig

            // Initialize with default frame (will be resized)
            super.init(uuid: uuid ?? .init(), frame: CGRect(x: 0, y: 0, width: 800, height: 600))

            // UIPasteControl and the system edit menu deliver paste contents as
            // item providers. Declaring the accepted types lets UIKit validate
            // paste without rootshell probing the general pasteboard first.
            let terminalPasteConfiguration = UIPasteConfiguration(forAccepting: UIImage.self)
            terminalPasteConfiguration.addAcceptableTypeIdentifiers([
                UTType.fileURL.identifier,
                UTType.url.identifier,
                UTType.pdf.identifier,
                UTType.plainText.identifier,
            ])
            pasteConfiguration = terminalPasteConfiguration
            refreshPanePresentationTitle(immediate: true)

            // The session controller owns this terminal's TerminalSession/PTY
            // and relays session events back through the TerminalSessionHost
            // protocol (which this view conforms to). Constructed after
            // super.init because it captures `self` as its host.
            self.surfaceController = TerminalSurfaceController(host: self)
            self.sessionController = TerminalSessionController(host: self)
            self.inputController = TerminalInputController()
            self.keyboardAccessoryController = TerminalKeyboardAccessoryController(host: self)
            self.connectionProgress = ConnectionProgressPresenter(host: self)

            state.onTitleChanged = { [weak self] in
                self?.refreshPanePresentationTitle()
            }
            state.onUserOverrideTitleChanged = { [weak self] in
                guard let self else { return }
                self.refreshPanePresentationTitle(immediate: true)
                if self.isHerdrPane {
                    self.publishHerdrTitle(immediate: true)
                }
            }
            state.onMouseCaptureChanged = { [weak self] oldValue, newValue in
                guard let self else { return }
                self.updateOutputCoalescingState()
                if oldValue && !newValue {
                    self.multiplexerScrollObserver?.reset()
                    self.handleMouseCaptureDidExitForScroll()
                }
                #if !targetEnvironment(macCatalyst)
                self.trackpadCursor?.refresh()
                #endif
            }
            state.onProgressReportChanged = { [weak self] in
                guard let self else { return }
                AgentAttentionCenter.shared.noteProgressChanged(terminal: self)
            }
            state.onSurfaceOverlayActivityChanged = { [weak self] in
                self?.syncSelectionHandlesForSurfaceActivity()
                self?.syncPasswordPromptKeyboardOwnership()
            }

            let terminalUUID = self.uuid
            outputPipeline.setURLRequestHandler { [weak self] url in
                // Drop background requests and replayed backlogs at receipt,
                // even if the main actor resumes after the app becomes
                // foreground again or the replay window lapses.
                guard !Ghostty.isAppBackgroundedAtomic,
                      !TerminalBellSuppressor.isSuppressed(terminalUUID),
                      SettingsStore.shared.value(Settings.Terminal.openLinksFromPrograms) else { return }
                Task { @MainActor [weak self] in
                    self?.openProgramURL(url)
                }
            }

            // A pipe-writer overflow dropped oldest output (reader stalled or
            // firehose). Non-tmux surfaces self-correct on the next repaint,
            // but a -CC gateway's control stream is now gapped: drive the same
            // full reset + recapture as a tssh output discard.
            outputPipeline.setWriterOverflowHandler { [weak self] droppedBytes in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let controller = self.tmuxController {
                        controller.resetForDiscard(outputLines: 0, outputBytes: droppedBytes)
                    } else if let binding = self.herdrPaneBinding {
                        // A herdr pane's screen is now gapped; ask the
                        // server for a fresh snapshot instead of guessing.
                        HerdrController.controller(forGateway: binding.gatewayUUID)?
                            .pipelineDidOverflow(terminalId: binding.terminalId)
                    } else if let binding = self.herdrCorePaneBinding {
                        // Dropped bytes leave the screen wrong; herdr-core
                        // repaints on a resumed attach.
                        HerdrCoreController.controller(forGateway: binding.gatewayUUID)?
                            .repaint(binding.address)
                    } else if let binding = self.rexPaneBinding {
                        // A Rex block's stream starts over with a fresh snapshot.
                        RexController.controller(forGateway: binding.gatewayUUID)?
                            .pipelineDidOverflow(blockID: binding.blockID)
                    } else if self.isTmuxGatewaySurfaceActive
                                || self.restoredWasTmuxGateway || self.isRestoringLocalTmux
                                || self.tmuxResumeRequested {
                        // Live or resuming -CC gateway whose first reconcile
                        // hasn't created the controller yet; stash so the
                        // reset isn't lost. Non-tmux surfaces fall through:
                        // the writer already logged the loss and the display
                        // self-corrects on the next repaint — stashing for
                        // them would fire a bogus reset if this tab later
                        // starts tmux -CC.
                        // ROOTSHELL-TMUX (id=tmux-overflow-stash)
                        self.pendingTmuxOverflowBytes &+= droppedBytes
                    }
                }
            }

            Ghostty.logger.info("TerminalView initialized for window \(windowId), deferring surface creation until view is in window")
            
            // Setup view properties
            setupView()
            
            #if !targetEnvironment(macCatalyst)
            mouseCaptureOverrideActive = !SettingsStore.shared.value(Settings.Gestures.mouseCaptureByDefault)
            #endif

            // Setup keyboard
            setupKeyboard()
            activeToolbarView?.setMouseCaptureOverrideActive(mouseCaptureOverrideActive)
        }
        
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported for this view")
        }
        
        nonisolated deinit {
            // Safety net - surface should already be freed by cleanup()
            // This handles edge cases where cleanup() wasn't called
            if let surface = self.surface {
                // Capture as Int to satisfy Sendable requirement (raw pointers aren't Sendable)
                let surfaceAddress = Int(bitPattern: surface)
                Task { @MainActor in
                    guard let ptr = UnsafeMutableRawPointer(bitPattern: surfaceAddress) else { return }

                    // Drop the surface from the registry before freeing it.
                    // teardownSurface() normally does this; if it didn't run, a
                    // stale entry would keep taking config pushes after the free
                    // and double-free the surface's link regexes.
                    if let app = Ghostty.App.shared {
                        app.unregisterSurfaceTab(ptr)
                        app.unregisterSurfaceWindow(ptr)
                        app.unregisterSurfaceDelegate(ptr)
                        app.unregisterSurface(ptr)
                    }

                    // Free on background queue - may block on IO thread join
                    nonisolated(unsafe) let surfacePtr = ptr
                    Self.ghosttyAPIQueue.async {
                        // Wait (bounded) for any in-flight background save before
                        // freeing. If the save doesn't finish within 500 ms, leak
                        // the surface rather than risk a use-after-free — the
                        // save dumps `ghostty_surface_dump_primary_screen` and
                        // freeing under it crashes. A wedged save would also
                        // saturate this serial queue and stall every queued
                        // occlusion/render call behind it.
                        let saveCompleted = ScrollbackPersistenceManager.waitForSurfaceSave(surfacePtr)
                        if saveCompleted {
                            SurfaceCallbackContext.freeSurface(surfacePtr)
                            MallocPressureRelief.request()
                        }
                    }
                }
            }
            // Note: windowFocusObservers cleanup is handled by cleanup() which should be called
            // before deallocation. We don't call unregisterWindowFocusObservers() here because:
            // 1. It's a MainActor-isolated method that can't be called from nonisolated deinit
            // 2. NotificationCenter observer tokens are automatically invalidated when deallocated
        }

        // MARK: - Cleanup

        /// Why the terminal is being torn down. Drives the resumable-session
        /// branch in `cleanup` — the wrong choice here either kills a server
        /// session the user wants preserved (`.userClose` / `.muxDetach` during
        /// a scene teardown) or strands a server session the user wanted
        /// closed (`.sceneTeardown` for an explicit tab close). Detach and
        /// Close Tab both leave a zmx session running (closing the client is
        /// zmx’s supported detach path).
        enum CleanupReason {
            /// User tapped Close Tab / closed the split. Send "close" to
            /// tsshd/mosh-server and delete local credentials. A zmx session
            /// stays alive on the host.
            case userClose
            /// Detaching from a multiplexer: tear down the local client like
            /// `.userClose` and leave a zmx session running.
            case muxDetach
            /// Scene/window is being torn down (rotation, app exit). Keep
            /// server-side session alive so resume can pick it back up.
            case sceneTeardown
            /// Continuity transfer: a peer device has already attached to
            /// the same server-side session and ack'd. Abandon transport
            /// silently AND delete local creds (peer owns the session now).
            case transferOut
        }

        /// Generic pane close funnel: a user-initiated close of this pane.
        /// Close paths that know they have a terminal call `cleanup(reason:)`
        /// directly with the appropriate reason.
        override func prepareForClose() {
            cleanup(reason: .userClose)
        }

        /// Re-home the child view controllers of the banners and the gateway
        /// page under the destination window's controller before the split tree
        /// inserts this pane.
        override func prepareForAttachment(to parentViewController: UIViewController?) -> Bool {
            enclosingTerminalScrollView?.refreshBannerParentViewControllers(parentViewController)
            guard let gatewayHost else { return true }
            guard let parentViewController else { return false }
            gatewayHost.rehome(under: parentViewController)
            return true
        }

        /// Explicitly cleanup resources before deallocation.
        /// Call this from MainView when closing a tab/split.
        func cleanup(reason: CleanupReason = .sceneTeardown) {
            ScrollbackPersistenceManager.shared.unregisterTerminal(uuid: self.uuid)
            stopRemotePortMonitor()
            closeImagePreviews()

            #if targetEnvironment(macCatalyst)
            clearCursorRegistration()
            #endif

            unregisterWindowFocusObservers()

            // 0. Remove any pending desktop notifications
            if !notificationIdentifiers.isEmpty {
                NotificationManager.shared.removeNotifications(identifiers: Array(notificationIdentifiers))
                notificationIdentifiers.removeAll()
            }

            // 0.5. Stop spinner animation
            connectionProgress.reset()

            if let ticketID = activeTransferTicketID {
                activeTransferTicketID = nil
                TrzszTransferInbox.shared.cancel(ticketID)
            }

            completeCleanupAfterSessionStop(reason: reason)
        }

        /// Remainder of ``cleanup(reason:)`` after session-stop work that
        /// used to run asynchronously (zmx kill). Close Tab now leaves zmx
        /// running, same as Detach.
        private func completeCleanupAfterSessionStop(reason: CleanupReason) {
            // 2. Stop the session and close the PTY. The per-session-type
            // teardown semantics (resumable Trzsz/Mosh keep the server session
            // alive for .sceneTeardown; .userClose / .muxDetach terminate)
            // live on the owning controller now. See TerminalSessionController.teardown.
            hideSelectionMagnifier(animated: false)
            loupeSecondaryClick = nil
            loupeLongPressGesture = nil
            sessionController.teardown(reason: reason)

            // 3. Cancel async tasks and timers
            activeUploader?.cancel()
            activeUploader = nil
            herdrCoreUploadTask?.cancel()
            herdrCoreUploadTask = nil
            outputMonitorTask?.cancel()
            outputMonitorTask = nil
            localMultiplexerRecoveryTask?.cancel()
            localMultiplexerRecoveryTask = nil
            transferAttachTask?.cancel()
            transferAttachTask = nil
            tmuxResumeGateReleaseTask?.cancel()
            tmuxResumeGateReleaseTask = nil
            tmuxResumeGateReleaseScheduled = false
            outputPipeline.cancel()
            scrollIndicatorHideWorkItem?.cancel()
            scrollIndicatorHideWorkItem = nil
            keyboardAccessoryController.tearDown()
            pendingDoubleTapActionTask?.cancel()
            pendingDoubleTapActionTask = nil
            hideSelectionHandles(animated: false)
            removeEditMenu()
            selectionMagnifierView?.dismiss(animated: false) {}
            selectionMagnifierView?.removeFromSuperview()
            selectionMagnifierView = nil
            selectionLoupe?.invalidate()
            selectionLoupe = nil
            selectionMagnifierPoint = nil
            mouseInteractionOverlayDismissTask?.cancel()
            mouseInteractionOverlayDismissTask = nil
            mouseInteractionOverlayHost?.view.removeFromSuperview()
            mouseInteractionOverlayHost = nil

            #if !targetEnvironment(macCatalyst)
            inputModeDismissTask?.cancel()
            inputModeDismissTask = nil
            if let obs = inputModeObserver {
                NotificationCenter.default.removeObserver(obs)
                inputModeObserver = nil
            }
            tearDownIOSScrollHandling()
            #else
            // Tear down Catalyst-specific NotificationCenter observers and timers.
            // NotificationCenter strongly retains block-based observers, so without
            // this each closed tab leaks one.
            tearDownCatalystScrollHandling()
            #endif

            multiplexerScrollObserver?.tearDown()
            multiplexerScrollObserver = nil
            state.tearDown()

            // 3.25. Stop any scroll or pointer display links
            cancelMomentumScrolling()
            clearNativeScrollActivity()
            stopRightClickMonitoring()

            // 4. Unregister/free surface and re-arm first-frame tracking for a
            // possible surface recreation.
            //
            // Tear down tmux gateway state bound to this surface BEFORE it is
            // freed. teardownSurface nils the view's surface now, then frees the
            // real surface async on ghosttyAPIQueue. The TmuxController captured
            // that surface as a raw pointer (always-on recovery watchdog, command
            // sends, and queued reconciles all deref it), and the response
            // pipeline reports this view as a gateway while tmuxController /
            // tmuxGatewayOwnerKey are set. Mirror the %exit teardown in
            // applyTmuxReconcile (minus the size-resync — the surface is going
            // away, not reverting to a shell): stop the controller's
            // surface-touching tasks, then clear the view-side gateway tracking so
            // a queued reconcile can't reuse the dead controller (it falls through
            // to applyTmuxReconcile's nil-surface guard) and a recreated surface
            // starts clean. No-op for non-gateway views (tmuxController == nil).
            // ROOTSHELL-TMUX (id=tmux-gateway-surface-freed)
            if let controller = tmuxController {
                controller.gatewaySurfaceWillBeFreed()
                sessionController.clearGatewayFastPath()
                tmuxGatewayOwnerKey = 0
                sessionController.resetGatewayReportFilter()
                tmuxController = nil
            }
            // A herdr gateway going away ends control mode with it, so the
            // registry never keeps a controller (and a local bridge process)
            // alive for a surface that no longer exists.
            if let controller = herdrController {
                controller.stop()
                herdrController = nil
            }
            if let controller = herdrCoreController {
                controller.stop()
                herdrCoreController = nil
            }
            // Loss stashed for a controller that never got created belongs to
            // the surface generation being torn down; don't let it fire a
            // reset on the next one. ROOTSHELL-TMUX (id=tmux-overflow-stash)
            pendingTmuxOverflowBytes = 0
            surfaceController.teardownSurface()

            // 5. Clear callbacks to break any retain cycles
            onAuthenticationRequired = nil
            onHostKeyValidationRequired = nil
            onKeyboardInteractiveChallengeRequired = nil
        }

        /// The external display's scale while this window presents there, else the screen's.
        var resolvedContentScale: CGFloat {
            ExternalDisplayPresentation.contentScale(forWindow: windowId) ?? traitCollection.displayScale
        }

        func refreshContentScale() {
            let scale = resolvedContentScale
            guard contentScaleFactor != scale else { return }
            contentScaleFactor = scale
            setNeedsLayout()
        }

        // MARK: - View Setup

        private func setupView() {
            // Configure view for transparency
            // Use clear background to allow window-level transparency to show through
            backgroundColor = .clear
            isOpaque = false
            
            // Enable user interaction
            isUserInteractionEnabled = true
            
            // FIX: Set content scale to match screen for Retina rendering
            // By default UIView has contentScaleFactor = 1.0, but we need 2.0+ for Retina
            self.contentScaleFactor = resolvedContentScale
            registerForTraitChanges([UITraitDisplayScale.self]) { (view: TerminalView, _) in
                view.refreshContentScale()
            }
            
            // Log display properties
            Ghostty.logger.info("Display properties:")
            Ghostty.logger.info("   contentScaleFactor: \(self.contentScaleFactor) (set to match screen)")
#if !os(visionOS)
            Ghostty.logger.info("   Display scale: \(self.traitCollection.displayScale)")
            if let screen = self.window?.screen {
                Ghostty.logger.info("   Screen nativeScale: \(screen.nativeScale)")
            }
#endif
            
            // Add tap gesture to show keyboard
            // Configure to not interfere with touch delivery for mouse capture mode
            let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            tapGesture.cancelsTouchesInView = false
            tapGesture.delaysTouchesBegan = false
            addGestureRecognizer(tapGesture)

            #if !targetEnvironment(macCatalyst)
            let touchOnlyDelegate = TouchOnlyGestureDelegate()
            touchOnlyTapDelegate = touchOnlyDelegate
            // The single tap waits for the double tap to fail, and UIKit holds
            // touchesEnded while it waits. Tracking the pointer here would
            // delay every click's button release by that timeout.
            tapGesture.delegate = touchOnlyDelegate

            let doubleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
            doubleTapGesture.numberOfTapsRequired = 2
            doubleTapGesture.cancelsTouchesInView = false
            doubleTapGesture.delaysTouchesBegan = false
            doubleTapGesture.delegate = touchOnlyDelegate
            addGestureRecognizer(doubleTapGesture)

            tapGesture.require(toFail: doubleTapGesture)
            #endif

            #if targetEnvironment(macCatalyst)
            // Mac Catalyst: Keep long press for trackpad click-and-drag selection.
            // Pointer only: a finger on a touch display uses the gestures below.
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress))
            longPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
            longPress.minimumPressDuration = 0.5
            longPress.cancelsTouchesInView = false
            longPress.delaysTouchesBegan = false
            addGestureRecognizer(longPress)
            #else
            // iOS/iPadOS: Use pan gesture for touch-based selection
            // Pan recognizes movement, context menu recognizes stillness - no conflict
            let selectionPan = UIPanGestureRecognizer(target: self, action: #selector(handleSelectionPan))
            selectionPan.minimumNumberOfTouches = 1
            selectionPan.maximumNumberOfTouches = 1
            selectionPan.cancelsTouchesInView = false
            selectionPan.delegate = self
            // Finger or pencil contacts, not mouse/trackpad
            selectionPan.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue),
            ]
            addGestureRecognizer(selectionPan)
            self.selectionPanGesture = selectionPan
            #endif

            // Long-press gesture for text selection in scroll mode (initially disabled)
            let selectionLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleSelectionLongPress))
            selectionLongPress.minimumPressDuration = 0.5
            selectionLongPress.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue),
            ]
            selectionLongPress.isEnabled = false
            selectionLongPress.delegate = self
            addGestureRecognizer(selectionLongPress)
            self.selectionLongPressGesture = selectionLongPress

            navigationGestures.install(on: self, terminal: self)

            // Single-finger pan for scrolling during mouse capture + scroll mode (initially disabled)
            let captureScrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleCaptureScrollPan))
            captureScrollPan.minimumNumberOfTouches = 1
            captureScrollPan.maximumNumberOfTouches = 1
            captureScrollPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            captureScrollPan.isEnabled = false
            captureScrollPan.delegate = self
            addGestureRecognizer(captureScrollPan)
            self.captureScrollPanGesture = captureScrollPan

            // Long press for mouse click during mouse capture + scroll mode (initially disabled)
            let captureLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleCaptureLongPress))
            captureLongPress.minimumPressDuration = 0.3
            captureLongPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            captureLongPress.cancelsTouchesInView = true
            captureLongPress.isEnabled = false
            captureLongPress.delegate = self
            addGestureRecognizer(captureLongPress)
            self.captureLongPressGesture = captureLongPress

            // Apply initial touch mode and observe changes
            applyTouchMode()
            setupTouchModeObserver()

            // Apply initial ASCII keyboard setting and observe changes
            applyASCIIKeyboardSetting()
            setupASCIIKeyboardObserver()
            setupWritingAssistance()
            setupTypingPrediction()
            setupImageFileAccess()
            #if targetEnvironment(macCatalyst)
            setupModifierFlagsObserver()
            #endif

            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            // Re-evaluate the home-indicator bottom inset live when the
            // "Extend Under Home Indicator" setting changes.
            setupBottomInsetObserver()
            #endif

            #if STANDALONE && targetEnvironment(macCatalyst)
            setupVisorResizeFlushObserver()
            #endif

            // Flush the size a dropped layout left behind when the overlay
            // keyboard-preservation latch releases.
            setupOverlayPreservationFlushObserver()

            // Add pointer interaction for mouse/trackpad support
            let pointerInteraction = UIPointerInteraction(delegate: self)
            addInteraction(pointerInteraction)
            #if !targetEnvironment(macCatalyst)
            self.pointerInteraction = pointerInteraction
            #endif

            // Add context menu interaction for copy/paste/split/etc
            // Note: Right-click in mouse capture mode (tmux, vim) is handled in the
            // contextMenuInteraction delegate by sending events to Ghostty and polling for release
            let contextInteraction = UIContextMenuInteraction(delegate: self)
            #if targetEnvironment(macCatalyst)
            // The interaction makes other long presses wait until it has
            // decided on a menu, which for a finger on Mac is not until it
            // lifts. Take the finger away from its recognizers; fingers use
            // the gestures above, and the pointer still gets its menu.
            let recognizersBefore = Set((gestureRecognizers ?? []).map(ObjectIdentifier.init))
            addInteraction(contextInteraction)
            let finger = NSNumber(value: UITouch.TouchType.direct.rawValue)
            for recognizer in gestureRecognizers ?? [] where !recognizersBefore.contains(ObjectIdentifier(recognizer)) {
                // Leave ones that take no touches at all (the key press driver) alone.
                guard recognizer.allowedTouchTypes.contains(finger) else { continue }
                recognizer.allowedTouchTypes = recognizer.allowedTouchTypes.filter { $0 != finger }
            }
            // The same interaction above the terminal is handled per touch.
            installTouchLiftObserver()
            #else
            addInteraction(contextInteraction)
            #endif
            self.contextMenuInteraction = contextInteraction

            // Add drop interaction for file/URL drag-and-drop
            let dropInteraction = UIDropInteraction(delegate: self)
            addInteraction(dropInteraction)

            // Enable user interaction for mouse events
            isUserInteractionEnabled = true

            // Add hover gesture for cursor management and right-click tracking
            // Works on Mac Catalyst and iPad with trackpad (iPadOS 13.4+)
            let hoverGesture = UIHoverGestureRecognizer(target: self, action: #selector(handleHoverGesture(_:)))
            addGestureRecognizer(hoverGesture)

            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            // Barrel double-tap (Pencil 2/Pro) = right-click at the pencil's
            // position (tap.hoverPose on hover-capable hardware, last contact
            // otherwise)
            let pencilInteraction = UIPencilInteraction(delegate: self)
            addInteraction(pencilInteraction)

            // Scribble assumes it can read back and edit the text it inserted,
            // which double-emits words into a write-only terminal (same failure
            // class as dictation). Suppress handwriting entirely; the pencil is
            // pointer/selection input here.
            let scribbleInteraction = UIScribbleInteraction(delegate: self)
            addInteraction(scribbleInteraction)
            #endif

            #if !targetEnvironment(macCatalyst)
            // Add pan gesture for right-click drag on iPad
            // UIContextMenuInteraction consumes touches on fresh tabs, so we use a gesture instead
            let rightClickPan = UIPanGestureRecognizer(target: self, action: #selector(handleRightClickPan(_:)))
            rightClickPan.allowedScrollTypesMask = [.continuous, .discrete]
            rightClickPan.minimumNumberOfTouches = 0  // Allow mouse/trackpad (no finger touches required)
            rightClickPan.maximumNumberOfTouches = 1
            rightClickPan.delegate = self
            addGestureRecognizer(rightClickPan)
            self.rightClickPanGesture = rightClickPan
            #endif

            // Setup platform-specific scroll handling
            // Mac Catalyst: scroll wheel via UIPanGestureRecognizer with scroll type mask
            // iOS/visionOS: finger pan gesture with UIDynamicAnimator for momentum
            setupScrollHandling()

            // Create scroll indicator
            setupScrollIndicator()
            setupCollapsedKeyboardToolbarButton()

        }
        
        /// Apply current touch mode settings to gesture recognizers
        func applyTouchMode() {
            let scrollMode = isTouchScrollMode
            let captured = isMouseCaptured
            selectionPanGesture?.isEnabled = !scrollMode
            selectionLongPressGesture?.isEnabled = scrollMode && !captured
            navigationGestures.update(scrollMode: scrollMode)
            enclosingTerminalScrollView?.updateKeyboardGestures(scrollMode: scrollMode)
            // Not gated on capture: the cached state can lag the C side, and a
            // recognizer enabled once it catches up misses the touch in progress.
            // gestureRecognizerShouldBegin checks the live state instead.
            captureScrollPanGesture?.isEnabled = scrollMode
            captureLongPressGesture?.isEnabled = scrollMode && captured
            #if !targetEnvironment(macCatalyst)
            trackpadCursor?.layoutScrollStrip()
            #endif
            applyTrackpadTabSwipeMode()
        }

        private func setupTouchModeObserver() {
            let observer = NotificationCenter.default.addObserver(
                forName: .touchModeChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyTouchMode() }
            }
            cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(observer) })

            // Re-apply when the user changes a swipe binding so that .preset(.none)
            // disables the recognizer (and any non-disabled binding re-enables it).
            let swipeObserver = NotificationCenter.default.addObserver(
                forName: SwipeGestureManager.bindingsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyTouchMode() }
            }
            cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(swipeObserver) })
        }

        private func applyASCIIKeyboardSetting() {
            let forceASCII = SettingsStore.shared.value(Settings.Keyboard.forceASCIIKeyboard)
            keyboardType = forceASCII ? .asciiCapable : .default
            if isFirstResponder {
                reloadInputViews()
            }
        }

        private func setupASCIIKeyboardObserver() {
            let observer = NotificationCenter.default.addObserver(
                forName: .forceASCIIKeyboardChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyASCIIKeyboardSetting() }
            }
            cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(observer) })
        }

        /// Reports Command going down or up to Ghostty as a key event, as
        /// AppKit's flagsChanged would. Ghostty answers a modifier key by
        /// re-checking the link under the pointer: no motion report, no pointer reveal.
        func syncLinkHoverCommandKey(mods: Ghostty.Input.Mods) {
            let down = mods.contains(.cmd)
            guard down != linkHoverCommandKeySent else { return }
            // A press needs a pointer resting in the focused pane. The release
            // always follows it, so an underline can never stick.
            if down {
                guard surface != nil, isFirstResponder, windowIsActiveForFocus(),
                      isMouseInsideView, !mousePressed else { return }
            }
            linkHoverCommandKeySent = down
            guard let surface,
                  let nativeKeyCode = Ghostty.Input.nativeKeyCode(for: .keyboardLeftGUI) else { return }
            let event = Ghostty.Input.KeyEvent(
                nativeKeyCode: nativeKeyCode,
                action: down ? .press : .release,
                mods: mods
            )
            _ = event.withCValue { ghostty_surface_key(surface, $0) }
        }

        #if targetEnvironment(macCatalyst)
        /// On Mac a modifier pressed on its own reaches no key handler, so
        /// AppKit's flags-changed events report Command for link hover.
        private func setupModifierFlagsObserver() {
            ModifierFlagsMonitor.installIfNeeded()
            let observer = NotificationCenter.default.addObserver(
                forName: ModifierFlagsMonitor.didChange,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let flags = note.userInfo?[ModifierFlagsMonitor.flagsKey] as? UInt ?? 0
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.syncLinkHoverCommandKey(mods: self.logicalMouseModifiers(ModifierFlagsMonitor.ghosttyMods(flags)))
                }
            }
            cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(observer) })
        }
        #endif

        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        private func setupBottomInsetObserver() {
            let observer = NotificationCenter.default.addObserver(
                forName: .terminalBottomInsetInvalidated,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshBottomInset() }
            }
            cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(observer) })
        }

        /// The reserved home-indicator bottom inset changed ("Extend Under Home
        /// Indicator" toggled). Clear the size dedupe so the grid recomputes against
        /// the new inset even when the view bounds are unchanged.
        private func refreshBottomInset() {
            surfaceController.invalidateCachedSize()
            updateBottomInset(deferringToSize: true)
            sizeDidChange(bounds.size)
        }
        #endif

        private func setupOverlayPreservationFlushObserver() {
            // The keyboard's end-frame layout settled: apply the resize held
            // since willShow/willHide while the keyboard is still moving.
            let settleObserver = NotificationCenter.default.addObserver(
                forName: .keyboardLayoutDidSettle,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.flushOverlayPreservationSuppressedResize()
                }
            }
            cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(settleObserver) })

            let observer = NotificationCenter.default.addObserver(
                forName: .overlayKeyboardPreservationEnded,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                // Hop one turn so any SwiftUI update the release triggered
                // (padding recompute when a pending hide was committed) lands
                // first and the flush pushes the final bounds exactly once.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.flushOverlayPreservationSuppressedResize()
                    }
                }
            }
            cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(observer) })
        }

        #if !targetEnvironment(macCatalyst)
        /// Sizes and resize confirmations that arrived while the window was
        /// in the background were dropped. An unchanged size sends nothing.
        private func resyncSizeAfterSceneActivation() {
            guard window != nil, !surfaceController.sizeUpdatesSuppressed else { return }
            let settled = surfaceController.isSettled(at: bounds.size, scale: contentScaleFactor)
            flushOverlayPreservationSuppressedResize()
            if settled { updatePTYSize() }
            if isHerdrPane { noteHerdrHostLayout() }
            // tmux splits and Rex panes at another client's grid report from here.
            enclosingSplitHost?.setNeedsLayout()
        }
        #endif

        /// Overlay keyboard preservation ended. Layouts that landed while it
        /// was armed were dropped and UIKit will not re-fire them, so push the
        /// current bounds through. Deliberately NO invalidateCachedSize():
        /// the cache reflects what was actually sent, so a clean round trip
        /// (bounds back where they started) dedupes away with zero pushes and
        /// zero SIGWINCH, while a genuine change (rotation while open) flows.
        private func flushOverlayPreservationSuppressedResize() {
            guard window != nil else { return }
            // Keep inset + size atomic: while background suppression is up,
            // sizeDidChange would bail after the inset applied, reflowing the
            // grid against the stale framebuffer. Skip both; foreground
            // recovery (clearSizeSuppression + relayout) re-applies them
            // together.
            guard !surfaceController.sizeUpdatesSuppressed else { return }
            updateBottomInset(deferringToSize: true)
            sizeDidChange(bounds.size)
        }

        #if STANDALONE && targetEnvironment(macCatalyst)
        private func setupVisorResizeFlushObserver() {
            let observer = NotificationCenter.default.addObserver(
                forName: .visorResizeSuppressionEnded,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.windowId == "visor" else { return }
                    self.flushVisorSuppressedResize()
                }
            }
            cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(observer) })
        }

        /// Visor resize suppression ended. Any layout that landed while it was
        /// active was dropped and UIKit will not re-fire it, so push the
        /// current bounds through. Deliberately NO invalidateCachedSize():
        /// the cached sizes reflect what was actually sent (written after all
        /// suppression gates), so a dropped resize mismatches the cache and
        /// flows, while an unchanged size dedupes away without touching
        /// Ghostty or the PTY (no spurious SIGWINCH/TUI redraw per toggle).
        private func flushVisorSuppressedResize() {
            // The cache records what was last SENT, which catches a resize the
            // suppression gate dropped but NOT a surface that is stale despite
            // a matching cache. That case leaves the grid taller than the view,
            // with its bottom rows (the shell input line on a multi-line
            // prompt) rendering past the visible bottom edge. Ask the surface
            // what size it believes it has and only overrule the cache when it
            // disagrees, so a healthy toggle still dedupes to nothing.
            let scale = contentScaleFactor
            if scale > 0, bounds.width > 0, bounds.height > 0,
               let grid = surfaceController.surfaceSize {
                let expectedWidth = UInt32(bounds.width * scale)
                let expectedHeight = UInt32(bounds.height * scale)
                let actualWidth = grid.width_px
                let actualHeight = grid.height_px
                if actualWidth != expectedWidth || actualHeight != expectedHeight {
                    Ghostty.logger.warning(
                        "visor surface drifted from view: surface=\(actualWidth)x\(actualHeight) expected=\(expectedWidth)x\(expectedHeight)")
                    surfaceController.invalidateCachedSize()
                }
            }

            sizeDidChange(bounds.size)
            if isHerdrPane { noteHerdrHostLayout() }
            let boundsSize = bounds.size
            let windowHeight = window?.bounds.height ?? -1
            let grid = surfaceController.surfaceSize
            let columns = grid?.columns ?? 0
            let rows = grid?.rows ?? 0
            Ghostty.logger.info("visor resize flush: bounds=\(boundsSize.width)x\(boundsSize.height) windowHeight=\(windowHeight) grid=\(columns)x\(rows)")
        }
        #endif

        private func setupScrollIndicator() {
            let indicator = UIView()
            indicator.backgroundColor = UIColor.white.withAlphaComponent(0.5)
            indicator.layer.cornerRadius = 2
            indicator.alpha = 0 // Hidden by default
            indicator.isUserInteractionEnabled = false
            addSubview(indicator)

            self.scrollIndicator = indicator

            // Observer that drives this same indicator with multiplexer-
            // derived values during mouse-captured scrolling. Hooked to the
            // surface and grid via closures so the observer stays decoupled
            // from the view's lifecycle.
            multiplexerScrollObserver = Ghostty.MultiplexerScrollIndicatorObserver(
                surfaceProvider: { [weak self] in self?.surface },
                gridSizeProvider: { [weak self] in
                    guard let size = self?.surfaceSize else { return nil }
                    return (rows: size.rows, cols: size.columns)
                },
                altScreenActive: { [weak self] in
                    self?.isMultiplexerScrollAlternateScreenActive ?? false
                },
                // Query the C side directly. The cached @Published
                // `isMouseCaptured` can lag tmux's mouse-on sequence (same
                // reason the scroll handlers query C directly — see comment
                // at TerminalViewScroll.swift:425).
                mouseCaptured: { [weak self] in
                    guard let surface = self?.surface else { return false }
                    return ghostty_surface_mouse_captured(surface)
                },
                onSample: { [weak self] sample in
                    self?.applyMultiplexerScrollSample(sample)
                }
            )
        }

        private func setupCollapsedKeyboardToolbarButton() {
            keyboardAccessoryController.setupCollapsedKeyboardToolbarButton()
        }

        private func collapseKeyboardToolbar() {
            keyboardToolbarCollapsed = true
            reloadInputViews()
        }

        @objc private func restoreCollapsedKeyboardToolbar() {
            keyboardToolbarCollapsed = false
            if !isFirstResponder {
                _ = becomeFirstResponder()
            }
            reloadInputViews()
        }

        private func updateCollapsedKeyboardToolbarButtonVisibility() {
            keyboardAccessoryController.setAIAgentOverlayActive(aiAgentOverlayActive)
        }

        private func updateCollapsedKeyboardToolbarButtonLayout() {
            keyboardAccessoryController.updateCollapsedKeyboardToolbarButtonLayout()
        }

        func hitTestCollapsedKeyboardToolbarButton(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            keyboardAccessoryController.hitTestCollapsedKeyboardToolbarButton(point, with: event)
        }

        /// Restore the full keyboard from toolbar-only mode, clearing the
        /// window's hide intent (and pinned state) so other tabs follow.
        func exitToolbarOnlyMode() {
            keyboardAccessoryController.exitToolbarOnlyMode()
        }

        private func setupKeyboard() {
            keyboardAccessoryController.setupKeyboard(delegate: self)
            #if os(iOS) && !targetEnvironment(macCatalyst)
            Self.observeSystemKeyboardDismissal()
            #endif
            setupInputModeObserver()
            setupModTapInterceptorCallbacks()
        }

        private func setupInputModeObserver() {
            #if !targetEnvironment(macCatalyst)
            refreshHardwareInputSourceSwitchAvailability()
            lastInputModePrimaryLanguage = textInputMode?.primaryLanguage
            inputModeObserver = NotificationCenter.default.addObserver(
                forName: UITextInputMode.currentInputModeDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleInputModeChange() }
            }
            #endif
        }

        private func setupModTapInterceptorCallbacks() {
            modTapInterceptor.onTapAction = { [weak self] action in
                guard let self else { return }

                if case .switchInputSource(let lang) = action {
                    self.applyInputLanguageSwitch(toPrimaryLanguage: lang)
                    return
                }

                guard let data = action.data else { return }

                if data == Data([0x1B]) {
                    if self.dismissSessionDiscoveryIfPresented() { return }
                    if self.aiAgentOverlayActive {
                        NotificationCenter.default.post(name: .toggleAIAgent, object: self)
                        return
                    }
                }

                NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
                self.sendUserInput(data)
            }
            modTapInterceptor.onModifierChanged = { [weak self] modifier in
                self?.virtualModTapModifier = modifier
            }
            modTapInterceptor.onSourceKeyResolved = { [weak self] rule, isHold in
                if rule.sourceKey == .capsLock && !isHold && rule.tapAction == .none {
                    self?.userWantsCapsLock.toggle()
                }
            }
        }
        
        // MARK: - Window Focus Management
        
        /// Whether this view's window currently owns focus (for herdr-core claims).
        var isInFocusedWindow: Bool { windowIsActiveForFocus() }

        private func windowIsActiveForFocus() -> Bool {
            // The override may only NARROW focus, never claim it while the scene
            // is not foreground-active. `updateWindowFocusState` leaves it armed
            // across an app transition to preserve the software keyboard, and a
            // stale `true` let becomeFirstResponder() present the keyboard under
            // lock (FrontBoard 0x2BAD45EC).
            #if !targetEnvironment(macCatalyst)
            if let scene = window?.windowScene, scene.activationState != .foregroundActive {
                return false
            }
            #endif
            if let windowActiveOverride {
                return windowActiveOverride
            }
            return windowGenuineFocusSignal()
        }

        /// Ground-truth "this window is the active/usable one" from live UIKit
        /// state, bypassing the `windowActiveOverride`. Used both as the override-nil
        /// fallback above and by `reassertVisibleIfNeeded` to detect (and heal) a
        /// `windowActiveOverride` stuck `false` after a missed `setWindowActive`.
        ///
        /// Mirrors `MainView.currentWindowIsKey`: on iPadOS/visionOS multi-window
        /// `isKeyWindow` is UNRELIABLE — multiple scenes can be `.foregroundActive`
        /// at once and it can false-positive on an inactive window. Since this signal
        /// can heal a (correctly) `false` override and then drive
        /// `focusDidChange(true)` from the delayed tab-switch backstop, trusting
        /// `isKeyWindow` here would let an inactive window steal first responder. So
        /// non-Catalyst requires the authoritative `activeAppearance` trait only;
        /// Catalyst keeps `isKeyWindow` (reliable there, matching MainView).
        func windowGenuineFocusSignal() -> Bool {
            guard let window = window else { return false }
            if let scene = window.windowScene, scene.activationState != .foregroundActive {
                return false
            }
            #if targetEnvironment(macCatalyst)
            return window.isKeyWindow
            #else
            return traitCollection.activeAppearance == .active
            #endif
        }

        override func setWindowActive(_ active: Bool) {
            // Don't let false poison the override before it has ever been true.
            // During cold start, isWindowFocused starts as false and every terminal
            // creation site calls setWindowActive(false) — sometimes even after the
            // view is in a window (e.g. TerminalContainer.updateUIView). Setting the
            // override to false blocks ALL focus recovery paths (didMoveToWindow,
            // window/scene notifications) because windowIsActiveForFocus() returns
            // the override value instead of checking real UIKit state.
            //
            // By only allowing false after the override has been set to true at least
            // once, we ensure: (1) cold start can't be poisoned regardless of timing,
            // (2) once the window has been active, defocusing works correctly.
            if !active && windowActiveOverride == nil {
                return
            }
            windowActiveOverride = active
            syncFocusForWindowStateChange()
            if herdrCorePaneBinding != nil {
                HerdrCoreController.controller(for: self)?.windowFocusDidChange()
            }
        }

        /// Per-window keyboard-ownership gate, driven synchronously by MainView
        /// from `isAnySheetPresented`. Mirrors `setWindowActive` but with no
        /// "has-been-true-once" latch: the flag is fed by a well-defined
        /// MainView edge, so a default `false` can never poison cold start.
        ///
        /// Raising it resigns first responder immediately (the overlay's field
        /// takes over); dropping it reconciles first responder back to this
        /// terminal when it is the logically focused one.
        override func setOverlayOwnsKeyboard(_ owns: Bool) {
            let wasOwned = overlayOwnsKeyboard
            sceneOverlayOwnsKeyboard = owns
            updateOverlayKeyboardOwnership(wasOwned: wasOwned)
        }

        /// Independent of MainView's sheet gate: a sheet opening or a herdr
        /// focus reconcile must not clear the picker's keyboard claim.
        func captureKeyboardForPaneZoom(owner: AnyObject) {
            let wasOwned = overlayOwnsKeyboard
            paneZoomKeyboardOwner = owner
            updateOverlayKeyboardOwnership(wasOwned: wasOwned)
        }

        func releaseKeyboardForPaneZoom(owner: AnyObject, restoreFocus: Bool) {
            guard paneZoomKeyboardOwner === owner else { return }
            let wasOwned = overlayOwnsKeyboard
            paneZoomKeyboardOwner = nil
            updateOverlayKeyboardOwnership(wasOwned: wasOwned, restoreFocus: restoreFocus)
        }

        private func updateOverlayKeyboardOwnership(wasOwned: Bool, restoreFocus: Bool = true) {
            let owns = overlayOwnsKeyboard
            guard wasOwned != owns else { return }
            Ghostty.logger.info("setOverlayOwnsKeyboard(\(owns)) terminal=\(self.uuid.uuidString.prefix(8)) isFR=\(self.isFirstResponder) logical=\(self.isLogicallyFocused)")
            if owns {
                if isFirstResponder {
                    // Snapshot the live toolbar reserve while it is still valid
                    // (it requires first responder). When we aren't focused —
                    // e.g. a rapid reopen before the reconcile restored us —
                    // keep the existing latch instead of clobbering it with 0.
                    overlayLatchedToolbarReserve =
                        keyboardAccessoryController?.reservedKeyboardToolbarHeightAtBottom ?? 0
                    _ = resignFirstResponder()
                }
            } else if restoreFocus {
                // Defer one runloop so the overlay's dismiss update fully
                // settles first: the search field resigns (endEditing) and its
                // @FocusState binding goes false. Claiming synchronously here
                // races that — the terminal would take first responder, then
                // SwiftUI re-asserts the still-true @FocusState on the
                // off-screen field and steals it back, then the field resigns,
                // leaving NOTHING focused. Letting the dismiss settle first
                // means the terminal claims into a quiet state nothing contests.
                DispatchQueue.main.async { [weak self] in
                    self?.reconcileFirstResponderAfterOverlayRelease(attempt: 0)
                }
            } else {
                clearOverlayLatchedToolbarReserve()
            }
        }

        /// Drive first responder back onto this terminal after a keyboard-owning
        /// overlay (the tab sidebar) is dismissed. The single synchronous
        /// becomeFirstResponder can fail TRANSIENTLY: the gate drops the instant
        /// the dismiss binding flips, while the overlay's hosting view is still
        /// on-screen mid-animation and the search field is still mid-resign, so
        /// UIKit can refuse the hand-off for a runloop or two. Unlike the old
        /// design this is a SINGLE owner that re-checks the gate every attempt
        /// and stops the moment the overlay returns — it converges without ever
        /// fighting the search field (which cannot be first responder once the
        /// gate is down anyway).
        private func reconcileFirstResponderAfterOverlayRelease(attempt: Int) {
            // Hard bails: the overlay came back (rapid reopen), we are no longer
            // the logically focused pane, or the window went inactive. Each is a
            // legitimate reason NOT to take the keyboard.
            guard !overlayOwnsKeyboard,
                  isLogicallyFocused,
                  windowIsActiveForFocus() else {
                // Overlay came back: keep the toolbar-reserve latch armed for
                // the reopened round trip. Any other bail means first responder
                // is never returning here — release the latch so padding
                // reflects reality.
                if !overlayOwnsKeyboard {
                    clearOverlayLatchedToolbarReserve()
                }
                Ghostty.logger.info("reconcile bail attempt=\(attempt) terminal=\(self.uuid.uuidString.prefix(8)) gate=\(self.overlayOwnsKeyboard) logical=\(self.isLogicallyFocused) winActive=\(self.windowIsActiveForFocus())")
                return
            }
            // A modal still presented at gate-down time is necessarily ANIMATING
            // AWAY: every tracked sheet/overlay is already dismissed (that's what
            // dropped the gate). A real `.sheet` — the YubiKey PIN prompt, the
            // settings sheet — keeps `presentedViewController` non-nil through its
            // ~300ms dismiss, far longer than the immediate yield-retries below can
            // outlast, which is why a modal sheet (unlike the non-modal sidebar)
            // used to lose the keyboard back to the terminal. So wait it out with a
            // short delay rather than bailing. Bounded, and harmless if some
            // untracked modal genuinely stays up — we never reach
            // becomeFirstResponder() while one is presented, so we can't steal it.
            if isModalPresented() {
                guard attempt < 24 else {
                    clearOverlayLatchedToolbarReserve()
                    Ghostty.logger.warning("reconcile GAVE UP (modal still presented) after \(attempt) attempts terminal=\(self.uuid.uuidString.prefix(8))")
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.reconcileFirstResponderAfterOverlayRelease(attempt: attempt + 1)
                }
                return
            }
            // A panel input already took the keyboard (the file manager's editor
            // when it leaves full size); don't take it back.
            if isFirstResponder || isHUDFieldFocused() {
                clearOverlayLatchedToolbarReserve()
                return
            }
            if becomeFirstResponder() {
                // First responder is back, so the live reserve computation is
                // valid again and the latch can drop without a layout jump.
                clearOverlayLatchedToolbarReserve()
                reloadInputViews()
                Ghostty.logger.info("reconcile SUCCESS attempt=\(attempt) terminal=\(self.uuid.uuidString.prefix(8))")
                return
            }
            guard attempt < 24 else {
                clearOverlayLatchedToolbarReserve()
                Ghostty.logger.warning("reconcile GAVE UP after \(attempt) attempts terminal=\(self.uuid.uuidString.prefix(8))")
                return
            }
            // Transient failure: re-attempt on the next runloop turn. No fixed
            // delay — just yield so the dismiss transition advances — and the
            // gate guard above invalidates this if the overlay reopens.
            DispatchQueue.main.async { [weak self] in
                self?.reconcileFirstResponderAfterOverlayRelease(attempt: attempt + 1)
            }
        }

        /// Drop the overlay toolbar-reserve latch and let SwiftUI recompute the
        /// bottom padding from live state. The version bump is a no-op layout
        /// when the live reserve matches the latched value.
        private func clearOverlayLatchedToolbarReserve() {
            guard overlayLatchedToolbarReserve > 0 else { return }
            overlayLatchedToolbarReserve = 0
            EffectManager.shared.notifyKeyboardToolbarLayoutChanged()
        }

        private func registerWindowFocusObservers() {
            guard let window = window else { return }
            if observedWindow === window { return }
            
            unregisterWindowFocusObservers()
            observedWindow = window
            observedScene = window.windowScene
            
            let center = NotificationCenter.default
            let didBecomeKey = center.addObserver(
                forName: UIWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncFocusForWindowStateChange() }
            }
            let didResignKey = center.addObserver(
                forName: UIWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncFocusForWindowStateChange() }
            }
            
            windowFocusObservers = [didBecomeKey, didResignKey]
            
            if let scene = observedScene {
                let didActivate = center.addObserver(
                    forName: UIScene.didActivateNotification,
                    object: scene,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        #if !targetEnvironment(macCatalyst)
                        self?.isPreservingResponderAcrossSceneDeactivation = false
                        self?.resyncSizeAfterSceneActivation()
                        #endif
                        self?.syncFocusForWindowStateChange()
                    }
                }
                let willDeactivate = center.addObserver(
                    forName: UIScene.willDeactivateNotification,
                    object: scene,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        #if !targetEnvironment(macCatalyst)
                        self?.isPreservingResponderAcrossSceneDeactivation = true
                        #endif
                        self?.syncFocusForWindowStateChange(sceneIsDeactivating: true)
                    }
                }
                windowFocusObservers.append(contentsOf: [didActivate, willDeactivate])
            }
        }
        
        private func unregisterWindowFocusObservers() {
            guard !windowFocusObservers.isEmpty else { return }
            let center = NotificationCenter.default
            for token in windowFocusObservers {
                center.removeObserver(token)
            }
            windowFocusObservers.removeAll()
            observedWindow = nil
            observedScene = nil
        }
        
        /// Background queue for Ghostty surface API calls that may block on the termio mailbox.
        /// When the mailbox is full (e.g., during heavy zellij output), calls like `ghostty_surface_set_focus`,
        /// `ghostty_surface_mouse_button`, and `ghostty_surface_key` can block indefinitely.
        /// By dispatching to this background queue, we keep the main thread free to run `appTick()`,
        /// which drains the mailbox and prevents deadlocks.
        nonisolated static let ghosttyAPIQueue = DispatchQueue(label: "com.rootshell.surface.api", qos: .userInitiated)

        /// Send mouse button event to Ghostty on background queue to avoid blocking main thread.
        func sendMouseButton(
            _ action: ghostty_input_mouse_state_e,
            button: ghostty_input_mouse_button_e,
            mods: ghostty_input_mods_e = Ghostty.Input.Mods.none.cMods
        ) {
            invalidateWritingAssistance()
            // A forwarded press owns the next release, even if a consumed
            // Cmd-click's release never arrived to clear the suppression.
            if action == GHOSTTY_MOUSE_PRESS { mouseReleaseSuppressedForLink = false }
            if let state = herdrEndpointPane {
                if state.capturesMouse {
                    state.mouse(kind: action == GHOSTTY_MOUSE_PRESS ? 0 : 1,
                                button: button == GHOSTTY_MOUSE_RIGHT ? 1 : (button == GHOSTTY_MOUSE_MIDDLE ? 2 : 0),
                                at: lastMousePosition ?? .zero)
                } else if action == GHOSTTY_MOUSE_RELEASE { state.endDrag() }
                return
            }
            guard let surface = surface else { return }
            // Surface userdata is unretained and a release can fire copy-on-select
            // callbacks. Hold one retain across them and drop it only on main.
            nonisolated(unsafe) let surfacePtr = surface
            let owner = Unmanaged.passRetained(self)
            Self.ghosttyAPIQueue.async {
                ghostty_surface_mouse_button(surfacePtr, action, button, mods)
                DispatchQueue.main.async { owner.release() }
            }
        }

        /// Send mouse scroll event to Ghostty on background queue to avoid blocking main thread.
        func sendMouseScroll(deltaX: Double, deltaY: Double, mods: ghostty_input_scroll_mods_t = Ghostty.Input.ScrollMods.none.cMods) {
            cancelHerdrReturnToLive()
            invalidateWritingAssistance()
            AgentAttentionCenter.shared.noteUserScrolling()
            if let state = herdrEndpointPane {
                state.scroll(deltaX: CGFloat(deltaX), deltaY: CGFloat(deltaY), at: lastMousePosition ?? .zero)
                return
            }
            guard let surface = surface else { return }
            Self.ghosttyAPIQueue.async {
                ghostty_surface_mouse_scroll(surface, deltaX, deltaY, mods)
            }
        }

        /// Set Ghostty's visual vertical scroll offset for smooth primary
        /// scrollback.
        func setSmoothScrollOffset(_ offset: CGFloat) {
            let normalizedOffset = max(0, offset)
            smoothScrollOffset = normalizedOffset
            smoothScrollActive = normalizedOffset > 0
            guard let surface = surface else { return }
            ghostty_surface_set_smooth_scroll_offset(surface, Double(normalizedOffset))
        }

        /// Set Ghostty's render-only signed rubber-band offset.
        func setRubberBandOffset(_ offset: CGFloat) {
            guard let surface = surface else { return }
            ghostty_surface_set_rubber_band_offset(surface, Double(offset))
        }

        /// Atomically scroll Ghostty to an absolute row and apply a render-only
        /// vertical offset for smooth primary scrollback.
        func scrollToRowSmooth(row: Int, offset: CGFloat, duringSelection: Bool = false) {
            let normalizedOffset = max(0, offset)
            smoothScrollOffset = normalizedOffset
            let bottomRow = scrollbarTotal > scrollbarLen ? Int(scrollbarTotal - scrollbarLen) : 0
            smoothScrollActive = normalizedOffset > 0 || row < bottomRow
            guard let surface = surface else { return }
            guard duringSelection else {
                ghostty_surface_scroll_to_row_smooth(surface, UInt(row), Double(normalizedOffset))
                return
            }
            // A parked drag temporarily shifts the viewport to address
            // exposed rows. Advance only after its prior restore has run.
            nonisolated(unsafe) let ptr = surface
            let owner = Unmanaged.passRetained(self)
            Self.ghosttyAPIQueue.async {
                ghostty_surface_scroll_to_row_smooth(ptr, UInt(row), Double(normalizedOffset))
                DispatchQueue.main.async { owner.release() }
            }
        }

        // Keep the drawable and keyboard travel fixed even when the grid
        // uses the space vacated by the docked keyboard.
        private var reservedKeyboardInset: CGFloat {
            enclosingTerminalScrollView?.keyboardGridExpanded == true ? 0 : bottomUnderlap
        }

        /// The portion of this surface's drawable that overlaps the window's
        /// bottom safe-area strip (the home-indicator region), in framebuffer
        /// pixels. We reserve this as a bottom inset so the grid stays above the
        /// strip while the drawable covers it, letting smooth-scroll overscan
        /// rows fill it on scrollback. Returns 0 when the terminal ends above the
        /// strip (keyboard/toolbar up pushes it up), when Solar's reserved ocean
        /// space owns the strip, or on platforms without a
        /// strip (macOS, home-button devices). Any band drawn below the pane under a
        /// glass toolbar (`bottomUnderlap`) is reserved the same way.
        func currentBottomInsetPixels() -> Double {
            let scale = contentScaleFactor
            guard scale > 0 else { return 0 }
            return visibleBottomInsetPixels() + Double(reservedKeyboardInset * scale)
        }

        /// The bottom inset within the pane itself, without the band it draws
        /// below it. Layouts that size panes by their frames budget only this.
        func visibleBottomInsetPixels() -> Double {
            guard reservesBottomSafeArea else { return 0 }
            if terminalEffectsEnabled,
               EffectManager.shared.terminalBottomInsetFraction > 0 { return 0 }
            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            // Reserve the home-indicator strip by default: it keeps a touch-safe
            // gap so the system home-swipe gesture doesn't intercept touches meant
            // for text selection near the bottom edge. This is intentionally
            // independent of Full Screen mode — the gesture is live even when the
            // indicator is dimmed/hidden, so the gap is still needed there. The
            // "Extend Under Home Indicator" setting lets the user drop the
            // reservation and run edge-to-edge.
            if PaddingManager.shared.extendUnderHomeIndicator { return 0 }
            #endif
            guard let window = self.window else { return 0 }
            let safeBottom = window.safeAreaInsets.bottom
            guard safeBottom > 0 else { return 0 }
            // The band drawn below the pane belongs to the underlap, not the strip.
            let frameInWindow = restingFrame(in: window)
                .divided(atDistance: reservedKeyboardInset, from: .maxYEdge).remainder
            let stripTop = window.bounds.maxY - safeBottom
            let overlap = min(max(0, frameInWindow.maxY - stripTop), safeBottom)
            let scale = contentScaleFactor
            guard scale > 0 else { return 0 }
            return Double(overlap * scale)
        }

        /// Where this surface sits in `window` once laid out. Inside its scroll
        /// wrapper the view moves with the scroll offset ahead of the next layout
        /// pass; insets read from that position change the grid mid-scroll.
        private func restingFrame(in window: UIWindow) -> CGRect {
            #if !targetEnvironment(macCatalyst)
            if let wrapper = enclosingTerminalScrollView, isDescendant(of: wrapper) {
                // The scroll view, and the surface with it, hangs the underlap below the wrapper.
                var resting = wrapper.bounds
                resting.size.height += bottomUnderlap
                return wrapper.convert(resting, to: window)
            }
            #endif
            return convert(bounds, to: window)
        }

        /// The portion of this surface's drawable above `topSafeEdge`, in
        /// framebuffer pixels. The grid starts below it while the scrollback
        /// above the viewport fills it.
        func currentTopInsetPixels() -> Double {
            guard topSafeEdge > 0, let window else { return 0 }
            let frameInWindow = restingFrame(in: window)
            let overlap = min(max(0, topSafeEdge - frameInWindow.minY), bounds.height)
            let scale = contentScaleFactor
            guard scale > 0 else { return 0 }
            return Double(overlap * scale)
        }

        /// The top inset in points, rounded and clamped like Surface.setTopInset.
        /// Multiplexer layouts budget it into the pane that touches the top.
        var topInsetPoints: CGFloat {
            let scale = contentScaleFactor
            guard scale > 0 else { return 0 }
            return CGFloat(min(max(currentTopInsetPixels().rounded(), 0), 10_000)) / scale
        }

        /// Push the current bottom and top insets to the core so the grid
        /// reserves the home-indicator strip (the drawable covers it;
        /// smooth-scroll overscan fills it on scrollback). Deduped, so it is
        /// safe to call on every layout pass.
        func updateBottomInset(deferringToSize: Bool = false) {
            surfaceController.updateBottomInset(deferringToSize: deferringToSize)
            relayoutMultiplexerForTopInset()
        }

        /// Multiplexers budget the top inset into the top pane's grid, so a
        /// change (such as top tabs toggling) re-lays out the tab after this pass.
        private func relayoutMultiplexerForTopInset() {
            let inset = topInsetPoints
            guard inset != lastMultiplexerTopInset else { return }
            lastMultiplexerTopInset = inset
            guard isMultiplexerPane else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let binding = tmuxPaneBinding {
                    TmuxController.controller(forOwnerSurface: binding.parentSurface)?
                        .reapplyLayout(windowID: binding.windowId)
                    NotificationCenter.default.post(name: .terminalLayoutInvalidation, object: nil)
                } else if isHerdrPane, !usesHerdrFallbackScrolling {
                    enclosingSplitHost?.herdrSurfaceMetricsDidChange()
                }
            }
        }

        /// Toggle mouse reporting via ghostty's built-in action.
        /// This flips `config.mouse_reporting` inside ghostty so that
        /// `ghostty_surface_mouse_captured()` returns false and mouse events
        /// are treated as selection instead of being reported to the program.
        func toggleMouseReporting() {
            guard let surface = surface else { return }
            mouseCaptureOverrideActive.toggle()
            activeToolbarView?.setMouseCaptureOverrideActive(mouseCaptureOverrideActive)

            queueMouseReportingFlip(surface)

            #if !targetEnvironment(macCatalyst)
            showMouseCaptureOverlay()
            #endif
        }

        /// Flips the surface's `mouse_reporting`. Ghostty resets it to the config
        /// value on every config update, so overridden panes flip again after one.
        /// Runs on `ghosttyAPIQueue`, in order with those updates.
        nonisolated static func flipMouseReporting(_ surface: ghostty_surface_t) {
            let action = "toggle_mouse_reporting"
            action.withCString { cString in
                _ = ghostty_surface_binding_action(surface, cString, UInt(action.utf8.count))
            }
        }

        /// Queued behind any pending config update, so a reload snapshotted
        /// before this flip cannot undo it.
        func queueMouseReportingFlip(_ surface: ghostty_surface_t) {
            // Retained and released on main so the view never deallocates on the API queue.
            let owner = Unmanaged.passRetained(self)
            Self.ghosttyAPIQueue.async {
                Self.flipMouseReporting(surface)
                DispatchQueue.main.async {
                    owner.takeRetainedValue().updateMouseCaptureState()
                }
            }
        }

        /// Dispatch a terminal binding action off the main thread so heavy
        /// mailbox contention doesn't block UI responsiveness.
        func performActionAsync(_ action: String) {
            if herdrEndpointPane?.action(action) == true { return }
            if action == "select_all" { enclosingTerminalScrollView?.discardParkedSelection() }
            invalidateWritingAssistance()
            guard let surface = surface else { return }
            let len = action.utf8CString.count
            if len == 0 { return }

            enclosingTerminalScrollView?.beginScrollNavigation(action)
            if TerminalScrollbarAvailabilityPolicy.Navigation.revealsIndicator(action) {
                noteUserScrollForScrollIndicator()
            }

            // The action's callbacks take the unretained userdata; a release on
            // the API queue could deallocate this view (and its gestures) there.
            let owner = Unmanaged.passRetained(self)
            Self.ghosttyAPIQueue.async {
                let performed = action.withCString { cString in
                    ghostty_surface_binding_action(surface, cString, UInt(len - 1))
                }

                DispatchQueue.main.async {
                    let view = owner.takeRetainedValue()
                    guard performed, view.surface != nil else { return }
                    if action == "select_all" { view.enclosingTerminalScrollView?.recordParkedSelectAllEnd() }
                    view.noteSelectionClearing(action)
                    view.scheduleSelectionHandleSync(afterGhosttyAppTick: true)
                }
            }
        }

        private func applyGhosttyFocus(_ focused: Bool) {
            guard lastAppliedGhosttyFocus != focused else { return }
            lastAppliedGhosttyFocus = focused
            HerdrController.controller(for: self)?.synchronizeEndpointTheme()
            if isRexPane { RexController.controller(for: self)?.paneFocusDidChange(self, focused: focused) }
            guard let surface = surface else { return }

            // Dispatch focus change to background queue to prevent main thread deadlock.
            // The termio mailbox can become full during heavy I/O (e.g., zellij startup),
            // causing ghostty_surface_set_focus to block indefinitely. By running on a
            // background queue, the main thread stays responsive for appTick().
            Self.ghosttyAPIQueue.async {
                ghostty_surface_set_focus(surface, focused)
            }

            // Refresh can stay on main thread - it just schedules a redraw.
            // Skip refreshing a surface that is already occluded/hiding on focus loss.
            if focused || isTabVisible {
                ghostty_surface_refresh(surface)
            }
        }

        private func selectionUIIsOccluded() -> Bool {
            selectionUIExternallyOccluded
                || selectionUISwipeSuppressed
                || isModalPresented()
                || aiAgentOverlayActive
                || themePickerOverlayActive
                || showsReconnectionOverlay
                || showComposeOverlay
                || searchState != nil
        }

        /// Whether anything over the terminal belongs to a touch selection.
        var tracksSelectionUI: Bool {
            selectionHandlesVisible || selectionWasTouchInitiated || selectionMenuTarget != nil
        }

        func selectionHandlesCanBePresented() -> Bool {
            isTabVisible
                && isLogicallyFocused
                && windowIsActiveForFocus()
                && window != nil
                && !selectionUIIsOccluded()
        }

        func setSelectionUIExternallyOccluded(_ occluded: Bool) {
            guard selectionUIExternallyOccluded != occluded else { return }
            selectionUIExternallyOccluded = occluded
            #if !targetEnvironment(macCatalyst)
            pointerInteraction?.invalidate()
            #endif
            if occluded {
                herdrEndpointPane?.cancelInteraction()
                syncSelectionHandlesForSurfaceActivity()
            } else {
                scheduleSelectionHandleSync(afterGhosttyAppTick: true)
            }
        }

        /// Suppress selection-handle presentation while this tab slides during
        /// an app-tab swipe, then restore it once the slide settles. On suppress
        /// the existing window-anchored handles are torn down (they can't follow
        /// the `.offset(x:)` slide); on release they're recreated at the final,
        /// settled geometry — so they appear once, in the right place, instead of
        /// flashing at the mid-slide position and then jumping.
        func setSelectionUISwipeSuppressed(_ suppressed: Bool) {
            guard selectionUISwipeSuppressed != suppressed else { return }
            selectionUISwipeSuppressed = suppressed
            if suppressed {
                herdrEndpointPane?.cancelInteraction()
                syncSelectionHandlesForSurfaceActivity()
            } else {
                scheduleSelectionHandleSync()
            }
        }

        /// Output can move or clear a selection without the core reporting it.
        /// Its content signal stays on while the handles or the menu follow one.
        private func updateSelectionContentInterest() {
            let wanted = selectionHandlesVisible || selectionMenuTarget != nil
            guard wanted != holdsSelectionContentInterest else { return }
            holdsSelectionContentInterest = wanted
            ghosttyApp?.setSurfaceContentEventsEnabled(wanted, interestID: uuid)
        }

        /// The core queues a screen clear, which drops the selection and, away
        /// from a prompt, reports nothing. It performs the action only when it
        /// will clear.
        private func noteSelectionClearing(_ action: String) {
            guard action == "clear_screen" else { return }
            selectionWasTouchInitiated = false
            hideSelectionHandles(animated: false)
            dismissSelectionMenu()
        }

        func syncSelectionHandlesForSurfaceActivity() {
            let activeSurface = selectionHandlesCanBePresented()
            if !activeSurface {
                hideSelectionMagnifier(animated: false)
            }
            syncSelectionHandles()
        }

        func scheduleSelectionHandleSync(afterGhosttyAppTick: Bool = false) {
            guard !selectionHandleSyncPending else { return }
            selectionHandleSyncPending = true

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.selectionHandleSyncPending = false
                if afterGhosttyAppTick {
                    self.ghosttyApp?.appTick()
                }
                self.syncSelectionHandlesForSurfaceActivity()
            }
        }

        /// Notify Ghostty of surface visibility (occlusion) state.
        /// When occluded (visible=false), the internal IOSDisplayLink stops
        /// and the renderer thread drops to low priority, saving GPU resources.
        /// Also notifies the session for CPU throttling (e.g., Mosh sessions).
        override func setOcclusion(_ visible: Bool) {
            // Only `false` dedups: `isTabVisible` can read true while the core
            // is still occluded (secure-draw drop, latched surface creation), so
            // a `true` re-assert must always reach the core.
            if !visible && hasExplicitTabVisibility && !isTabVisible {
                return
            }
            Ghostty.logger.debug("setOcclusion(\(visible)): terminal=\(self.uuid.uuidString.prefix(8))")
            hasExplicitTabVisibility = true
            isTabVisible = visible
            if !visible {
                cancelMomentumScrolling()
                stopRightClickMonitoring()
            }
            #if targetEnvironment(macCatalyst)
            if !visible {
                clearCursorRegistration()
            }
            #endif
            syncSelectionHandlesForSurfaceActivity()

            // Notify session of visibility change for CPU throttling
            session?.setTabVisible(visible)
            setRemotePortMonitorVisible(visible)
            // An image that came while this pane was hidden shows now.
            if visible, state.imagePreviews?.announced != nil { enclosingTerminalScrollView?.updateImageStack() }

            surfaceController.setOcclusion(visible)
            if visible {
                synchronizeScrollbarFromSurfaceIfNeeded()
                updateHerdrGatewayOverlay()
                updateRexGatewayOverlay()
            }
        }

        /// Backstop re-assert used by the tab-switch + foreground reconcile paths
        /// to guarantee a surface that should be on-screen is actually un-occluded
        /// and (when it should be focused) holds first responder.
        ///
        /// Post the GhosttyKit merge a surface stranded at `flags.visible == false`
        /// hard-stops its render thread (a permanent freeze, not a soft pause).
        /// `setOcclusion(true)` silently no-ops when the surface was briefly nil at
        /// the original switch and never retries; `becomeFirstResponder()` can be
        /// refused mid scene/keyboard event. This recovers both: re-asserting
        /// occlusion is a cheap core no-op when already visible (the renderer drops
        /// same-value `.visible` messages), and the focus retry funnels through the
        /// same gates (`overlayOwnsKeyboard`, modal, `windowIsActiveForFocus`) as
        /// every other claimer, so it is a correct no-op when focus must not move.
        ///
        /// Returns `true` when a first-responder retry was actually attempted.
        @discardableResult
        func reassertVisibleIfNeeded(shouldFocus: Bool, reason: String) -> Bool {
            // A liveness backstop must never change the tab model's visibility
            // decision. In particular, hidden tmux panes intentionally render no
            // first frame; their timeout used to reach this method and wake the
            // full-size Metal surface until the tab was manually visited.
            guard isTabVisible else {
                LifecycleDebugLogger.shared.checkpoint("FG.tabSwitch.reassert.skipped", ms: nil, [
                    ("reason", "tabHidden"),
                    ("caller", reason),
                    ("terminal", String(self.uuid.uuidString.prefix(8))),
                ])
                return false
            }

            let surfaceAlive = surface != nil
            // Real render-thread liveness (not the Swift-side `isTabVisible`
            // belief): a frozen tab that logs vsyncRunning=true with a large
            // vsyncTickAgeMs is the CADisplayLink wedge captured directly.
            var vsyncRunning = false
            var vsyncTickAgeMs: Int64 = -1
            if let s = surface {
                vsyncRunning = ghostty_surface_vsync_running(s)
                vsyncTickAgeMs = ghostty_surface_vsync_last_tick_age_ms(s)
            }
            setOcclusion(true)
            var winActive = windowIsActiveForFocus()
            var healedOverride = false
            var focusRetried = false
            if shouldFocus,
               isLogicallyFocused,
               !isFirstResponder,
               !overlayOwnsKeyboard,
               !isHUDFieldFocused(),
               !isModalPresented() {
                // A `windowActiveOverride` stuck `false` (a terminal that missed a
                // `setWindowActive(true)` propagation) blocks first responder even
                // though the window is genuinely active. Heal it from ground truth
                // so focus can land — the focus-half of the freeze on non-active
                // tabs. `setWindowActive` itself reconciles first responder, and the
                // explicit retry below is belt-and-suspenders.
                if !winActive, windowGenuineFocusSignal() {
                    healedOverride = true
                    setWindowActive(true)
                    winActive = windowIsActiveForFocus()
                }
                if winActive {
                    focusRetried = true
                    _ = focusDidChange(true)
                }
            }

            LifecycleDebugLogger.shared.checkpoint("FG.tabSwitch.reassert.surface", ms: nil, [
                ("reason", reason),
                ("terminal", String(self.uuid.uuidString.prefix(8))),
                ("shouldFocus", shouldFocus),
                ("surface", surfaceAlive),
                ("isTabVisible", isTabVisible),
                ("isFR", isFirstResponder),
                ("logical", isLogicallyFocused),
                ("overlayKbd", overlayOwnsKeyboard),
                ("winActive", winActive),
                ("healedOverride", healedOverride),
                ("focusRetried", focusRetried),
                ("vsyncRunning", vsyncRunning),
                ("vsyncTickAgeMs", vsyncTickAgeMs),
            ])
            return focusRetried
        }

        /// Deterministically pauses renderer-owned work from the deferred
        /// background transition before persistence and suspend-oriented
        /// cleanup continue.
        @discardableResult
        override func pauseRendererForBackground(timeoutNanoseconds: UInt64 = 200_000_000) -> Bool {
            isTabVisible = false
            cancelMomentumScrolling()
            stopRightClickMonitoring()

            #if targetEnvironment(macCatalyst)
            clearCursorRegistration()
            #endif

            // Notify session of visibility change for CPU throttling.
            session?.setTabVisible(false)

            return surfaceController.pauseRendererForBackground(timeoutNanoseconds: timeoutNanoseconds)
        }

        /// Pauses the renderer off the main thread so the scene update never
        /// blocks on the renderer thread's drain ack.
        func requestRendererDrainToIdleAsync(timeoutNanoseconds: UInt64 = 200_000_000) {
            isTabVisible = false
            let terminalID = uuid.uuidString
            let connection = connectionConfig.lifecycleDebugKind
            surfaceController.requestRendererDrainToIdleAsync(
                terminalID: terminalID,
                connection: connection,
                timeoutNanoseconds: timeoutNanoseconds
            )
        }

        // MARK: - Background Lifecycle

        /// Pauses reconnection UI (timers and spinners) when entering background.
        /// Prevents cursor corruption from escape sequences written while backgrounded.
        func pauseReconnectionUI() {
            // Suppress PTY size updates during background to prevent SIGWINCH cursor corruption
            suppressPTYSizeUpdates = true
            Ghostty.logger.info("pauseReconnectionUI: PTY size updates suppressed")

            sessionController.pauseReconnectionUI()

            // Tell the session itself to pause periodic work (Trzsz health
            // monitor, Citadel heartbeat probes) and to abort any in-flight
            // cleanup that's parked on a dead FD. This is the watchdog-kill
            // mitigation — a wedged session keeps work queued for the main
            // actor, and that's what trips the scene-update watchdog on
            // foreground return.
            session?.pauseForBackground()
        }

        /// Resumes reconnection UI after returning from background.
        func resumeReconnectionUI() {
            // Re-enable PTY size updates now that we're back in foreground
            clearSizeSuppression()

            sessionController.resumeReconnectionUI()

            // Re-arm session-level periodic work paused in pauseReconnectionUI.
            session?.resumeForForeground()

        }

        /// Clears the size suppression flag. Called immediately when scene becomes active
        /// to ensure layout passes don't get incorrectly suppressed.
        func clearSizeSuppression() {
            if surfaceController.clearSizeSuppression() {
                Ghostty.logger.info("clearSizeSuppression: PTY size updates re-enabled")
            }

            // Force a fresh size sync. UIKit may have laid out views during
            // the foreground scene-update transaction (rotation, multitasking,
            // keyboard show/hide while we were backgrounded), but those
            // sizeDidChange calls were suppressed by the atomic / suppress
            // gates above. Now that suppression is cleared, UIKit will not
            // re-fire layout on its own — push current dims through
            // ghostty_surface_set_size + updatePTYSize so both ghostty's grid
            // and the shell's tty know the correct size. Without this the
            // shell wedges at whatever dim was last seen pre-background and
            // helix / cursor render is corrupt until the user manually
            // triggers a real resize.
            // A size the IO thread already applied queues no resize and so
            // no pty_resize action; resend a window change dropped while
            // backgrounded. Decided before set_size, which updates the
            // requested size at once. A changed size arrives through the action.
            let applied = surfaceController.surfaceHasAppliedFramebuffer(
                for: bounds.size, scale: contentScaleFactor)
            surfaceController.invalidateCachedSize()
            sizeDidChange(bounds.size)
            if applied {
                updatePTYSize()
            }
            // The host may have grown while this pane remained clamped to
            // herdr's old grid, so no PTY grid callback will report it.
            if isHerdrPane { noteHerdrHostLayout() }
        }

        /// Clears stale touch/selection state when entering background.
        /// Prevents ghost selections from touches that were interrupted by app switch.
        func clearTouchState() {
            herdrEndpointPane?.cancelInteraction()
            let preserveTouchSelection = hasTerminalTextSelection

            isSelecting = false
            selectionStartPoint = nil
            mousePressed = false
            selectionStartedFromPan = false
            suppressSelectionUntilTouchEnd = false
            isSelectionDelayPending = false
            selectionDelayTimer?.invalidate()
            selectionDelayTimer = nil
            fingerDragActive = false
            if !preserveTouchSelection {
                selectionWasTouchInitiated = false
            }
        }

        /// Check if a modal/sheet is presented over the root view controller
        private func isModalPresented() -> Bool {
            guard let rootVC = window?.rootViewController else { return false }
            return rootVC.presentedViewController != nil
        }

        private func isHUDFieldFocused() -> Bool {
            guard let window else { return false }
            return DraggableHUDHostView.ownsFirstResponder(in: window)
        }

        /// Focus went somewhere outside the app, as the system takes it during a
        /// Duo fold: nothing in the window took it and nothing here wants it.
        var lostFocusOutsideWindow: Bool {
            guard let window, isLogicallyFocused, !isFirstResponder, windowIsActiveForFocus(),
                  !overlayOwnsKeyboard, !isModalPresented(), !isHUDFieldFocused() else { return false }
            return Self.firstResponder(in: window) == nil
        }

        static func firstResponder(in view: UIView) -> UIView? {
            if view.isFirstResponder { return view }
            // A lazy compactMap followed by first can evaluate the matching
            // subtree twice at every level. Visit each view at most once.
            for child in view.subviews {
                if let responder = firstResponder(in: child) { return responder }
            }
            return nil
        }

        private func syncFocusForWindowStateChange(sceneIsDeactivating: Bool = false) {
            let windowActive = windowIsActiveForFocus()
            #if !targetEnvironment(macCatalyst)
            if (!windowActive || sceneIsDeactivating),
               shouldPreserveFirstResponderForSoftwareKeyboardAppTransition(sceneIsDeactivating: sceneIsDeactivating) {
                applyGhosttyFocus(true)
                return
            }
            #endif

            let shouldFocus = windowActive && (isLogicallyFocused || shouldBecomeFirstResponderWhenReady)
            // The rendered cursor (surface focus) follows LOGICAL focus only.
            // `shouldBecomeFirstResponderWhenReady` stays part of shouldFocus
            // so it can still drive the become-attempt below, but it must not
            // paint an active cursor: an armed-but-unconsumed flag on a
            // non-focused pane (armed by a bare becomeFirstResponder caller
            // that then failed, or pending a window event) would otherwise
            // light up a second active cursor on every window event / view
            // reparent — visible as two focused cursors across tmux splits in
            // one tab. Every legitimate focus path sets isLogicallyFocused
            // alongside the flag, so real focus is unaffected.
            // ROOTSHELL-TMUX (id=tmux-focus-cursor-logical-only)
            applyGhosttyFocus(windowActive && isLogicallyFocused)
            if windowActive {
                scheduleSelectionHandleSync(afterGhosttyAppTick: true)
            } else {
                syncSelectionHandlesForSurfaceActivity()
            }

            if shouldFocus {
                shouldBecomeFirstResponderWhenReady = false
                // Don't steal focus if a sheet/modal is presented - this prevents
                // keyboard from appearing over Settings, PIN dialogs, etc.
                if isModalPresented() {
                    Ghostty.logger.info("syncFocusForWindowStateChange: skipping focus - modal presented")
                    #if !targetEnvironment(macCatalyst)
                    // A resign refused while inactive leaves the keyboard over the sheet.
                    // Deferred so the app's didBecomeActive clears the secure-draw latch first.
                    if overlayOwnsKeyboard && isFirstResponder {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.overlayOwnsKeyboard, self.isFirstResponder,
                                  self.isModalPresented(), self.windowIsActiveForFocus() else { return }
                            _ = self.resignFirstResponder()
                        }
                    }
                    #endif
                    return
                }
                // In-hierarchy overlays and focused passthrough HUD fields
                // are not presented VCs. Yield to their keyboard ownership;
                // Find intentionally leaves the terminal logically focused.
                if overlayOwnsKeyboard || isHUDFieldFocused() {
                    return
                }
                if window != nil && !isFirstResponder {
                    let result = becomeFirstResponder()
                    if result {
                        reloadInputViews()
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                            guard let self = self else { return }
                            guard self.windowIsActiveForFocus(),
                                  self.isLogicallyFocused,
                                  !self.isFirstResponder else { return }
                            // A modal or HUD field may take focus after scheduling.
                            if self.isModalPresented() || self.isHUDFieldFocused() {
                                Ghostty.logger.info("syncFocusForWindowStateChange retry: skipping focus - modal or HUD owns keyboard")
                                return
                            }
                            let retryResult = self.becomeFirstResponder()
                            if retryResult {
                                self.reloadInputViews()
                            }
                        }
                    }
                }
            } else {
                #if targetEnvironment(macCatalyst)
                clearCursorRegistration()
                #endif
                resetKeyboardInteractionState(sendSyntheticKeyReleases: true)
                #if targetEnvironment(macCatalyst)
                // The character palette temporarily deactivates the window.
                // Keep its text-input destination installed: resigning here
                // leaves UIKit with no responder when the palette commits.
                // Ghostty focus was cleared above; real pane/overlay handoffs
                // still resign through their own focus paths.
                if isLogicallyFocused && !windowActive { return }
                #endif
                if isFirstResponder {
                    _ = resignFirstResponder()
                }
            }
        }

        /// Clear a stale "focused" cursor on a pane that is not actually
        /// focused. A pane can be left with surface focus = true but no
        /// first-responder status when a focus attempt half-completed (the
        /// immediate cursor-true in focusDidChange(true) with a failed
        /// becomeFirstResponder, or a window event on a flag-armed pane).
        /// Only the focused-pane bookkeeping (`tab.focusedTerminal`) gets a
        /// paired unfocus, so any other pane's stray cursor persists —
        /// rendered as multiple active cursors across tmux splits. Safe to
        /// call broadly: no-op for the real focused pane.
        /// ROOTSHELL-TMUX (id=tmux-focus-cursor-sweep)
        func clearStaleGhosttyFocus() {
            guard !isLogicallyFocused, !isFirstResponder else { return }
            applyGhosttyFocus(false)
        }

        /// Re-assert UIKit first responder for the pane that is logically
        /// focused. Idempotent and safe to call repeatedly: every precondition
        /// is re-checked, so it cannot steal focus from a pane the user has
        /// since selected (`isLogicallyFocused` goes false via
        /// `setFocusedTerminal` / `focusPane`). Driven by TmuxController's
        /// focus watchdog after a tmux reconcile, whose split-tree rebuild can
        /// transiently defeat the one-shot retries in
        /// `syncFocusForWindowStateChange` / `didMoveToWindow`.
        /// A focused passthrough HUD field is intentional keyboard ownership,
        /// not lost terminal focus. Direct taps and HUD dismissal still use
        /// becomeFirstResponder() to hand the keyboard back explicitly.
        /// ROOTSHELL-TMUX (id=tmux-focus-reassert)
        @discardableResult
        func reassertFirstResponderIfFocused() -> Bool {
            if isFirstResponder { return true }
            guard isLogicallyFocused,
                  window != nil,
                  windowIsActiveForFocus(),
                  !overlayOwnsKeyboard,
                  !isHUDFieldFocused(),
                  !isModalPresented() else { return false }
            if becomeFirstResponder() {
                // Consume the one-shot hint here too: every other successful
                // acquisition path consumes it, and a stale true would let a
                // later window-key event re-focus this pane after the user
                // moved on.
                shouldBecomeFirstResponderWhenReady = false
                reloadInputViews()
            }
            return isFirstResponder
        }

        #if !targetEnvironment(macCatalyst)
        private func shouldPreserveFirstResponderForSoftwareKeyboardAppTransition(
            sceneIsDeactivating: Bool = false
        ) -> Bool {
            let tracker = KeyboardTracker.shared
            guard isLogicallyFocused,
                  !tracker.isHardwareKeyboard else {
                return false
            }

            // Toolbar-only mode counts too: its input view is below the
            // tracker's software-keyboard threshold, but losing first
            // responder drops the toolbar reserve and resizes the terminal.
            let keyboardWasVisibleOrPreserving =
                tracker.isSoftwareKeyboardVisible ||
                tracker.isPreservingSoftwareKeyboardForAppTransition ||
                (toolbarOnlyMode && isFirstResponder)
            guard keyboardWasVisibleOrPreserving else { return false }

            let appOrSceneIsLeaving =
                sceneIsDeactivating ||
                isPreservingResponderAcrossSceneDeactivation ||
                UIApplication.shared.applicationState != .active ||
                window?.windowScene?.activationState != .foregroundActive

            return appOrSceneIsLeaving
        }
        #endif

        /// Set up subscription to theme override changes
        func setupThemeOverrideSubscription() {
            ThemeOverrideManager.shared.overridesDidChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] change in
                    self?.handleThemeOverrideChange(change)
                }
                .store(in: &cancellables)
        }

        /// Handle theme override changes - refresh surface theme if this surface is affected
        private func handleThemeOverrideChange(_ change: ThemeOverrideManager.ThemeOverrideChange) {
            guard let surface = self.surface else { return }

            // Check if this change affects us
            let isAffected: Bool
            switch change.scope {
            case .tab:
                // Tab change affects us if our tab ID matches
                isAffected = containingTabID?.uuidString == change.id
            case .window:
                // Window change affects us if our window ID matches
                isAffected = windowId == change.id
            }

            if isAffected {
                Ghostty.logger.info("Theme override changed for this surface, refreshing theme")
                ghosttyAppRef?.refreshSurfaceTheme(surface, tabId: containingTabID, windowId: windowId)
            }
        }

        override func retargetWindow(to newWindowId: String) {
            guard windowId != newWindowId else { return }
            windowId = newWindowId
            refreshContentScale()
            guard let surface else { return }
            ghosttyAppRef?.registerSurfaceWindow(surface, windowId: newWindowId)
            ghosttyAppRef?.refreshSurfaceTheme(surface, tabId: containingTabID, windowId: newWindowId)
        }

        // MARK: - Input Mode Indicator

        #if !targetEnvironment(macCatalyst)
        private func handleInputModeChange() {
            guard isFirstResponder else { return }

            refreshHardwareInputSourceSwitchAvailability()

            // Switching input source can re-populate the system Shortcuts bar;
            // re-clear so the language pill stays hidden across Globe presses.
            clearInputAssistantsRecursively()

            let newLang = textInputMode?.primaryLanguage
            guard newLang != lastInputModePrimaryLanguage else { return }
            if newLang == "emoji" || lastInputModePrimaryLanguage == "emoji" {
                resetKeyboardInteractionState(sendSyntheticKeyReleases: true)
                keyboardAccessoryController?.clearOneShotModifiers()
            }
            lastInputModePrimaryLanguage = newLang

            // Skip the first change — it fires when the view becomes first responder
            // or on app launch, not from a user-initiated Globe key press.
            inputModeChangeCount += 1
            guard inputModeChangeCount > 1 else { return }

            guard let lang = newLang else { return }
            let displayName = Locale.current.localizedString(forIdentifier: lang) ?? lang
            showInputModeOverlay(displayName)
        }

        private func refreshHardwareInputSourceSwitchAvailability() {
            #if os(visionOS)
            hasHardwareInputSourceSwitchAvailable = false
            #else
            let inputModeCount = UITextInputMode.activeInputModes
                .compactMap(\.primaryLanguage)
                .count
            hasHardwareInputSourceSwitchAvailable = inputModeCount > 1
            #endif
        }

        func showInputModeOverlay(_ text: String) {
            inputModeDismissTask?.cancel()

            if let host = inputModeOverlayHost {
                // Update existing overlay
                host.rootView = InputModeOverlayView(text: text)
                host.view.layer.removeAllAnimations()
                host.view.alpha = 1.0
            } else {
                // Create overlay using same hosting pattern as DimensionOverlayView
                let host = UIHostingController(rootView: InputModeOverlayView(text: text))
                host.sizingOptions = [.intrinsicContentSize]
                host.view.backgroundColor = .clear
                host.view.translatesAutoresizingMaskIntoConstraints = false

                addSubview(host.view)
                NSLayoutConstraint.activate([
                    host.view.centerXAnchor.constraint(equalTo: centerXAnchor),
                    host.view.centerYAnchor.constraint(equalTo: centerYAnchor),
                ])
                inputModeOverlayHost = host

                host.view.alpha = 0
                UIView.animate(withDuration: 0.15, delay: 0, options: .curveEaseOut) {
                    host.view.alpha = 1.0
                }
            }

            // Auto-dismiss after 0.5s
            inputModeDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { return }
                self.hideInputModeOverlay()
            }
        }

        private func hideInputModeOverlay() {
            guard let host = inputModeOverlayHost else { return }
            UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseIn, animations: {
                host.view.alpha = 0
            }, completion: { [weak self] _ in
                host.view.removeFromSuperview()
                self?.inputModeOverlayHost = nil
            })
        }

        // MARK: - Mouse Interaction Overlay

        private func showMouseCaptureOverlay() {
            let text = mouseCaptureOverrideActive
                ? String(localized: "Mouse Capture Off")
                : String(localized: "Mouse Capture On")
            showMouseInteractionOverlay(text: text)
        }
        #endif

        /// Feedback belongs to the terminal, so releasing the original hold and
        /// dismissing its loupe cannot remove the confirmation prematurely.
        func showMouseInteractionOverlay(text: String) {
            mouseInteractionOverlayDismissTask?.cancel()

            if let host = mouseInteractionOverlayHost {
                host.rootView = InputModeOverlayView(text: text)
                host.view.layer.removeAllAnimations()
                host.view.alpha = 1.0
                bringSubviewToFront(host.view)
            } else {
                let host = UIHostingController(rootView: InputModeOverlayView(text: text))
                host.sizingOptions = [.intrinsicContentSize]
                host.view.backgroundColor = .clear
                host.view.translatesAutoresizingMaskIntoConstraints = false
                host.view.isUserInteractionEnabled = false

                addSubview(host.view)
                let centerY = host.view.centerYAnchor.constraint(equalTo: centerYAnchor)
                NSLayoutConstraint.activate([
                    host.view.centerXAnchor.constraint(equalTo: centerXAnchor),
                    centerY,
                ])
                mouseInteractionOverlayCenterY = centerY
                mouseInteractionOverlayHost = host
            }
            updateMouseInteractionOverlayPlacement()

            // Start the fade only after a full visible interval, rather than
            // immediately animating alpha back to zero with an animation delay.
            mouseInteractionOverlayDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled, let self else { return }
                self.hideMouseInteractionOverlay()
            }
        }

        func updateMouseInteractionOverlayPlacement() {
            mouseInteractionOverlayCenterY?.constant = -bottomUnderlap / 2
            dimensionOverlayCenterY?.constant = -bottomUnderlap / 2
        }

        private func hideMouseInteractionOverlay() {
            guard let host = mouseInteractionOverlayHost else { return }
            // A new confirmation during this fade gets its own host; this
            // completion must never remove or clear a newer confirmation.
            mouseInteractionOverlayHost = nil
            UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseIn, animations: {
                host.view.alpha = 0
            }, completion: { _ in
                host.view.removeFromSuperview()
            })
        }

        /// Sets whether the AI Agent overlay is active for this terminal's tab.
        /// When active, the keyboard toolbar is suppressed.
        func setAIAgentOverlayActive(_ active: Bool) {
            guard aiAgentOverlayActive != active else { return }
            aiAgentOverlayActive = active
            reloadInputViews()
            syncSelectionHandlesForSurfaceActivity()
        }

        /// Beside the sidebar the terminal stays usable: AI mode holds only while it
        /// isn't focused, so a tap brings its own keyboard and the chat's keyboard
        /// gets no stray toolbar row.
        func setAIAgentSidebarOpen(_ open: Bool) {
            guard aiAgentSidebarOpen != open else { return }
            aiAgentSidebarOpen = open
            setAIAgentOverlayActive(open && !isFirstResponder)
        }

        func setThemePickerOverlayActive(_ active: Bool) {
            guard themePickerOverlayActive != active else { return }
            themePickerOverlayActive = active
            syncSelectionHandlesForSurfaceActivity()
        }

        // MARK: - UIView Overrides

        // NOTE: We do NOT override layerClass to CAMetalLayer.
        // Ghostty's Metal renderer creates and manages its own CAMetalLayer,
        // which it adds as a sublayer to our view's default layer (per Metal.zig iOS path)
        
        #if targetEnvironment(macCatalyst)
        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow !== window { finishHardwareTextChange() }
            super.willMove(toWindow: newWindow)
        }
        #endif

        override func didMoveToWindow() {
            super.didMoveToWindow()

            if window == nil {
                keyboardAccessoryController?.dismissFloatingTouchKeyboard()
                keyboardAccessoryController?.releaseTouchKeyboardState()
                Ghostty.logger.warning("didMoveToWindow called but window is nil!")
                unregisterWindowFocusObservers()
                applyGhosttyFocus(false)
                clearNativeScrollActivity()
                resetKeyboardInteractionState(sendSyntheticKeyReleases: true)
                syncSelectionHandlesForSurfaceActivity()
                #if targetEnvironment(macCatalyst)
                clearCursorRegistration()
                #else
                isMouseInsideView = false
                #endif
                return
            }
            
            // A pane reattached after its window started or stopped presenting
            // on an external display (a minimized tmux pane) takes that scale
            // before its surface is sized.
            refreshContentScale()
            registerWindowFocusObservers()
            updateHerdrGatewayOverlay()
            updateRexGatewayOverlay()

            clearInputAssistantsRecursively()

            Ghostty.logger.info("didMoveToWindow: surface=\(self.surface != nil), isLogicallyFocused=\(self.isLogicallyFocused), shouldBecomeFirstResponderWhenReady=\(self.shouldBecomeFirstResponderWhenReady)")

            // If we have a surface but it's not created yet (deferred), create it now
            if surface == nil {
                Ghostty.logger.info("View added to window, creating Ghostty surface now...")
                createSurface()
            }
            
            syncFocusForWindowStateChange()

            // Defense-in-depth for cold start: if this terminal should be focused
            // but syncFocusForWindowStateChange() didn't succeed (window not key yet),
            // schedule a backup retry.
            if isLogicallyFocused && !isFirstResponder {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self,
                          self.isLogicallyFocused,
                          !self.isFirstResponder,
                          self.window != nil else { return }
                    guard self.windowIsActiveForFocus() else { return }
                    if self.isModalPresented() || self.isHUDFieldFocused() { return }
                    let result = self.becomeFirstResponder()
                    if result {
                        self.reloadInputViews()
                        Ghostty.logger.info("didMoveToWindow backup retry succeeded")
                    }
                }
            }

            syncSelectionHandlesForSurfaceActivity()

            sizeDidChange(frame.size)
        }
        
        // MARK: - First Frame Readiness

        /// True once the renderer has presented at least one frame for the
        /// current surface since it was last occluded (occlusion empties the
        /// frame on screen). The core attaches an empty "IOSurfaceLayer"
        /// sublayer at surface creation; its `contents` stays nil until the
        /// renderer thread presents. Until then a freshly opened tab is fully
        /// transparent, so the tab-swap gating in TabsModel keeps the previous
        /// tab visible via `notifyOnFirstFrame`.
        var hasRenderedFirstFrame: Bool {
            surfaceController.hasRenderedFirstFrame
        }

        /// The core's renderer layer; its `contents` is the live frame's
        /// IOSurface, which a mirror layer can share (tab exposé previews).
        var rendererLayer: CALayer? {
            surfaceController.rendererLayer()
        }

        /// Invoke `callback` on the main actor once the first frame has been
        /// presented. Fires immediately if it already has.
        func notifyOnFirstFrame(_ callback: @escaping @MainActor () -> Void) {
            surfaceController.notifyOnFirstFrame(callback)
        }

        /// Re-arm tracking so a recreated surface waits for its own first
        /// frame again. Pending callbacks are dropped (the tab-swap state
        /// machine re-registers per selection change).
        func resetFirstFrameTracking() {
            surfaceController.resetFirstFrameTracking()
        }

        // MARK: - Surface Creation

        private func createSurface() {
            surfaceController.createSurfaceIfNeeded()
        }
        
        override func layoutSubviews() {
            super.layoutSubviews()
            updateBrightnessHUDPlacement()
            updateMouseInteractionOverlayPlacement()
            layoutGatewayOverlay()
            #if !targetEnvironment(macCatalyst)
            trackpadCursor?.boundsDidChange()
            #endif

            // On Mac Catalyst, batch the sublayer-frame change with the
            // surface-size update inside one CATransaction so Core Animation
            // commits the new bounds together with the synchronous draw the
            // IOSurfaceLayer triggers via needsDisplayOnBoundsChange. Without
            // this, rapid window resize can commit new layer bounds while
            // the renderer is still producing old-size frames, which then
            // get discarded by IOSurfaceLayer's size check — leaving the
            // layer with stale (smaller) contents pinned top-left.
            #if targetEnvironment(macCatalyst)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            #endif

            // FIX: Ghostty's iOS Metal renderer creates IOSurfaceLayer that doesn't auto-resize
            // Always update the sublayer frame to match view bounds. Skip subview
            // layers: a stretched scroll indicator flashes as a full-pane sheet.
            if let sublayers = self.layer.sublayers {
                for sublayer in sublayers where !(sublayer.delegate is UIView) {
                    if sublayer.frame != self.bounds {
                        sublayer.frame = self.bounds
                    }
                    // The core sets the renderer layer's contentsScale only at
                    // surface creation; it must follow display-scale changes.
                    if sublayer.contentsScale != contentScaleFactor {
                        sublayer.contentsScale = contentScaleFactor
                    }
                }
            }

            // Update scroll indicator position when layout changes
            updateScrollIndicatorLayout()
            updateCollapsedKeyboardToolbarButtonLayout()
            keyboardAccessoryController.hostDidLayout()

            // Reserve the bottom safe-area strip as a per-surface inset BEFORE
            // reporting the (now taller, safe-area-ignoring) size, so the grid is
            // computed at its final row count in one step instead of briefly
            // growing into the strip and snapping back. Deduped internally.
            // If the size changes too, both are applied together by sizeDidChange.
            updateBottomInset(deferringToSize: true)

            // sizeDidChange itself gates on the keyboard resize hold, so
            // bounds seen while a show/hide settles are skipped here and
            // re-applied by the settle flush.
            sizeDidChange(bounds.size)

            #if targetEnvironment(macCatalyst)
            CATransaction.commit()
            #endif

            if selectionHandlesVisible || selectionWasTouchInitiated || selectionMagnifierPoint != nil {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.syncSelectionHandles()
                    if let point = self.selectionMagnifierPoint {
                        if let handle = self.activeHandleDrag {
                            self.updateSelectionMagnifier(at: point, for: handle)
                        } else {
                            self.updateCaptureMagnifier(at: point)
                        }
                    }
                }
            }
        }
        
        override var canBecomeFirstResponder: Bool {
            return true
        }

        #if targetEnvironment(macCatalyst)
        // Suppress the system focus ring on Mac Catalyst.
        // Without this, AppKit draws a blue outline around the first-responder
        // UITextInput view, which conflicts with our custom split focus border.
        override var focusEffect: UIFocusEffect? {
            get { nil }
            set { }
        }
        #endif

        @discardableResult
        override func becomeFirstResponder() -> Bool {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            guard iPadVisorController.permitsFocus(self) else { return false }
            #endif
            guard !gatewayDialogOwnsKeyboard else { return false }
            if !isFirstResponder { invalidateWritingAssistance(resetDocument: true) }
            refreshWritingAssistanceTraits()
            // Gate: while a keyboard-owning overlay (tab sidebar, connection
            // sidebar, any sheet) is up in this window, the terminal must not
            // hold first responder — the overlay's own field owns the keyboard.
            // This single check neutralizes every async first-responder claimer
            // (focusDidChange's deferred retry, syncFocusForWindowStateChange,
            // didMoveToWindow, the tmux focus watchdog, setFocusedTerminal's
            // retry) deterministically: they all funnel here and read the live
            // flag, so a stale retry from a prior sidebar-toggle cycle is a
            // correct no-op instead of a focus thief.
            guard !overlayOwnsKeyboard else {
                Ghostty.logger.info("becomeFirstResponder() BLOCKED on terminal \(self.uuid.uuidString.prefix(8)) - overlay owns keyboard")
                return false
            }

            // Guard: Only allow becoming first responder if logically focused or pending initial focus
            // This prevents old terminals from stealing focus during view hierarchy updates
            guard isLogicallyFocused || shouldBecomeFirstResponderWhenReady else {
                Ghostty.logger.info("becomeFirstResponder() BLOCKED on terminal \(self.uuid.uuidString.prefix(8)) - not logically focused")
                return false
            }
            
            guard windowIsActiveForFocus() else {
                Ghostty.logger.info("becomeFirstResponder() BLOCKED on terminal \(self.uuid.uuidString.prefix(8)) - window inactive")
                return false
            }

            // Acquiring first responder installs our custom inputView and runs a
            // UIInputWindowController placement animation, which draws into the
            // lock snapshot while the latch is armed (FrontBoard 0x2BAD45EC).
            // Left to the foreground resume, which re-focuses from
            // `isLogicallyFocused` (preserved here) rather than a re-armed hint —
            // a stale hint on a pane that later loses focus is a focus thief.
            guard !Ghostty.isSecureDrawProhibitedAtomic else {
                Ghostty.logger.info("becomeFirstResponder() BLOCKED on terminal \(self.uuid.uuidString.prefix(8)) - secure draw prohibited")
                return false
            }

            // Before the input views are chosen, so they are the terminal's own.
            if aiAgentSidebarOpen { setAIAgentOverlayActive(false) }

            // Apply the window's hide intent before acquiring first responder
            // so inputView already returns the toolbar/empty view and the
            // keyboard never flashes on tab switch or overlay dismissal.
            keyboardAccessoryController?.activateTouchKeyboardState()
            keyboardAccessoryController?.reconcileWithHideIntent()

            // Tmux focus reconciliation may reassert focus on the current
            // responder. Its input session is already installed.
            let result: Bool
            if isFirstResponder {
                result = true
            } else {
                // After claiming the window's keyboard, so its placement is this pane's.
                keyboardAppearance = resolvedKeyboardAppearance
                result = super.becomeFirstResponder()
            }
            if !result, aiAgentSidebarOpen { setAIAgentOverlayActive(true) }

            if result {
                MenuShortcutState.shared.setTerminalResponder(self, active: true)
                #if os(iOS) && !targetEnvironment(macCatalyst)
                keyboardAccessoryController?.updateScrollbackPosition()
                #endif
                // Consume the one-shot focus hint on EVERY successful
                // acquisition, not just the syncFocusForWindowStateChange
                // path. Bare becomeFirstResponder() callers (tab-close
                // auto-move, TmuxController.selectTab) otherwise leave it
                // armed forever, and a later view reparent (tmux split tree
                // rebuild) re-runs syncFocus where the stale flag steals
                // first responder back to an unfocused pane.
                // ROOTSHELL-TMUX (id=tmux-focus-stale-flag)
                shouldBecomeFirstResponderWhenReady = false
                clearInputAssistantsRecursively()
                keyboardAccessoryController?.scheduleFloatingTouchKeyboardUpdate()
                #if !targetEnvironment(macCatalyst)
                // No keyboard toolbar on Catalyst; a bump would only re-render every window.
                EffectManager.shared.scheduleCoalescedKeyboardToolbarLayoutChanged()
                #endif
            }

            // Sync Ghostty surface focus when UIKit grants us focus
            // This ensures Ghostty cursor state matches UIKit even when
            // becomeFirstResponder() is called directly (e.g., from session ready callbacks)
            if result, self.surface != nil {
                Ghostty.logger.debug("becomeFirstResponder() SUCCESS on terminal \(self.uuid.uuidString.prefix(8)) - setting Ghostty focus")
                applyGhosttyFocus(true)
                // Point the sequence tracker's deferred-action callback at the
                // currently focused view. didMoveToWindow fires on window entry
                // regardless of focus, so installing there would leave the
                // callback aimed at whichever view most recently entered a
                // window rather than the one actually receiving keystrokes.
                installSequenceTrackerTimeoutHandler()
            } else if !result {
                keyboardAccessoryController?.abandonTouchKeyboardActivation()
                Ghostty.logger.debug("becomeFirstResponder() FAILED on terminal \(self.uuid.uuidString.prefix(8)) - not setting Ghostty focus")
            }

            return result
        }

        @discardableResult
        override func resignFirstResponder() -> Bool {
            invalidateWritingAssistance(resetDocument: true)
            #if !targetEnvironment(macCatalyst)
            if shouldPreserveFirstResponderForSoftwareKeyboardAppTransition() {
                Ghostty.logger.info("resignFirstResponder() blocked to preserve software keyboard during app transition")
                applyGhosttyFocus(true)
                return false
            }
            #endif

            // Tearing down the input view set animates an input-window placement
            // move, which draws into the lock snapshot (FrontBoard 0x2BAD45EC).
            // Responder status is frozen until the foreground resume reconciles it.
            if isFirstResponder, Ghostty.isSecureDrawProhibitedAtomic {
                Ghostty.logger.info("resignFirstResponder() blocked on terminal \(self.uuid.uuidString.prefix(8)) - secure draw prohibited")
                return false
            }

            // toolbarOnlyMode is derived from the window hide intent and
            // re-applied in becomeFirstResponder(); leaving it set here avoids
            // a layout invalidation on every overlay open and tab switch.
            if keyboardToolbarCollapsed {
                keyboardToolbarCollapsed = false
            }
            Ghostty.logger.debug("resignFirstResponder() called on terminal \(self.uuid.uuidString.prefix(8))")
            keyboardAccessoryController?.cancelTouchKeyboardInteraction()
            let result = super.resignFirstResponder()
            if result {
                MenuShortcutState.shared.setTerminalResponder(self, active: false)
                if aiAgentSidebarOpen { setAIAgentOverlayActive(true) }
                // Ownership ends only on a real focus loss. An incoming
                // terminal has usually claimed the keyboard already, in which
                // case this is a no-op and its floating card survives.
                keyboardAccessoryController?.releaseTouchKeyboardState()
                #if targetEnvironment(macCatalyst)
                // No keyboard toolbar on Catalyst; a bump would only re-render every window.
                CatalystAppDelegate.noteContinuityPasteboardTargetResigned(self)
                #else
                EffectManager.shared.scheduleCoalescedKeyboardToolbarLayoutChanged()
                #endif
                #if os(iOS) && !targetEnvironment(macCatalyst)
                if isLogicallyFocused {
                    Self.lastResignedTerminal = self
                    Self.lastResignedAt = .now
                }
                #endif
            }

            // Sync Ghostty surface focus when UIKit resigns us
            // This handles auto-resign when another view becomes first responder
            if result, self.surface != nil {
                Ghostty.logger.debug("resignFirstResponder() SUCCESS - clearing Ghostty focus")
                applyGhosttyFocus(false)
            }

            // Focus loss can swallow key-up events for modifiers and special keys.
            // Reset all tracked keyboard state so we don't synthesize stale modifiers
            // after the view becomes active again.
            resetKeyboardInteractionState(sendSyntheticKeyReleases: true)

            // Drop any sequence prefix we armed. Without this, a pending Ctrl+A
            // on this terminal would persist in the shared tracker and arm the
            // next-focused terminal's first keystroke.
            KeySequenceTracker.shared.resetIfOwnedBy(self)

            return result
        }

        #if os(iOS) && !targetEnvironment(macCatalyst)
        /// The focused terminal that last gave up first responder, and when.
        /// Apple's keyboard hide key resigns the responder, then announces
        /// the dismissal a few milliseconds later.
        private static weak var lastResignedTerminal: TerminalView?
        private static var lastResignedAt: ContinuousClock.Instant?

        /// Posted by UIKit only for a dismissal the user asked the keyboard for.
        private static let systemKeyboardDismissalObserver: NSObjectProtocol =
            NotificationCenter.default.addObserver(
                forName: Notification.Name("UIKeyboardPrivateDidRequestDismissalNotification"),
                object: nil, queue: nil
            ) { _ in
                MainActor.assumeIsolated {
                    guard let terminal = lastResignedTerminal,
                          let resignedAt = lastResignedAt,
                          resignedAt.duration(to: .now) < .milliseconds(500) else { return }
                    lastResignedTerminal = nil
                    terminal.keepKeyboardHiddenAfterSystemDismissal()
                }
            }

        static func observeSystemKeyboardDismissal() {
            _ = systemKeyboardDismissalObserver
        }

        /// Apple's hide key acts as the toolbar's: focus returns without the
        /// keys, so the first touch of a scroll cannot bring them back.
        private func keepKeyboardHiddenAfterSystemDismissal() {
            guard lostFocusOutsideWindow else { return }
            keyboardAccessoryController?.recordSystemKeyboardDismissal()
            _ = becomeFirstResponder()
        }
        #endif

#if !os(visionOS)
        override var inputAccessoryView: UIView? {
            return keyboardAccessoryController.inputAccessoryView
        }

        override var inputViewController: UIInputViewController? {
            keyboardAccessoryController.inputViewController
        }

        override var inputView: UIView? {
            return keyboardAccessoryController.inputView
        }

        /// Set when a `reloadInputViews()` was deferred because the keyboard was
        /// mid-animation; flushed once in `keyboardDidFinishAnimationLayout()`.
        private var pendingInputViewReload = false

        override func reloadInputViews() {
            // UIKit has nothing to reload for an inactive or detached
            // responder. More importantly, iPadOS 27 may still have another
            // field's remote-keyboard placeholder installed during a responder
            // handoff; rebuilding this terminal's input set then can cross the
            // two view hierarchies and raise an uncaught Auto Layout exception.
            guard isFirstResponder, window != nil else {
                pendingInputViewReload = false
                return
            }

            // Rebuilding the input view set moves the input window placement,
            // which animates and draws. That lands in the lock snapshot while
            // the secure-draw latch is armed — FrontBoard 0x2BAD45EC.
            guard !Ghostty.isSecureDrawProhibitedAtomic else {
                pendingInputViewReload = false
                return
            }

            // iOS 27 nil-anchors the input-accessory host
            // (-[NSLayoutAnchor initWithItem:attribute:] asserts item != nil) if we
            // rebuild the input view set while a keyboard placement animation is in
            // flight. Defer and coalesce one reload to the animation-end hook.
            // (crash VA6agg6U2YLDoCuhST_j2)
            if KeyboardTracker.shared.isKeyboardAnimating {
                pendingInputViewReload = true
                return
            }
            pendingInputViewReload = false
            keyboardAppearance = resolvedKeyboardAppearance
            super.reloadInputViews()
        }

        /// Flush a reload deferred by `reloadInputViews()` while the keyboard
        /// animated. Lives in the class body (not an extension) so it can call
        /// `super`; invoked from `keyboardDidFinishAnimationLayout()`.
        fileprivate func flushPendingInputViewReloadIfNeeded() {
            guard pendingInputViewReload else { return }
            guard isFirstResponder, window != nil else {
                pendingInputViewReload = false
                return
            }
            // Same secure-mode rule as `reloadInputViews()`: never rebuild the
            // input set while the lock snapshot could capture it.
            guard !Ghostty.isSecureDrawProhibitedAtomic else {
                pendingInputViewReload = false
                return
            }
            pendingInputViewReload = false
            keyboardAppearance = resolvedKeyboardAppearance
            super.reloadInputViews()
        }
#endif

        // MARK: - Hardware Keyboard Language Pill Suppression
        //
        // iPadOS 18 draws a floating "input source" pill (the minimised
        // Shortcuts bar — Apple calls it the "language button" in user docs)
        // in a corner of the screen whenever a UITextInput-conforming view is
        // first responder, a hardware keyboard is attached, and more than one
        // input source is installed. There is no public API to hide it.
        //
        // Clearing inputAssistantItem on the view AND recursively on every
        // subview, then reapplying on the lifecycle hooks that can re-populate
        // the bar, suppresses it without breaking CJK IME composition.
        //
        // iPadOS 18's always-on pill vanished in later majors, but iPadOS 27
        // shows a sibling (globe/language + mic + return cluster) whenever an
        // Apple Pencil interacts with a focused text input and a hardware
        // keyboard is attached. Clearing the assistant groups suppresses that
        // one too; the terminal ships no shortcut-bar buttons, so there is
        // nothing to lose on any version.
        private static let suppressLanguagePill: Bool = {
            ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 18
        }()

        override var inputAssistantItem: UITextInputAssistantItem {
            let item = super.inputAssistantItem
            #if !os(visionOS)
            if Self.suppressLanguagePill {
                item.leadingBarButtonGroups = []
                item.trailingBarButtonGroups = []
            }
            #endif
            return item
        }

        private func clearInputAssistantsRecursively(_ view: UIView? = nil) {
            #if !os(visionOS)
            guard Self.suppressLanguagePill else { return }
            if view == nil {
                let count = subviews.count
                if lastClearedInputAssistantSubviewCount == count,
                   inputAssistantItem.leadingBarButtonGroups.isEmpty,
                   inputAssistantItem.trailingBarButtonGroups.isEmpty {
                    return
                }
                lastClearedInputAssistantSubviewCount = count
            }
            let root = view ?? self
            if !root.inputAssistantItem.leadingBarButtonGroups.isEmpty {
                root.inputAssistantItem.leadingBarButtonGroups = []
            }
            if !root.inputAssistantItem.trailingBarButtonGroups.isEmpty {
                root.inputAssistantItem.trailingBarButtonGroups = []
            }
            for subview in root.subviews {
                clearInputAssistantsRecursively(subview)
            }
            #endif
        }

        // MARK: - Text Input

        var hasText: Bool {
            return true // Terminal can always accept input
        }

        // MARK: UITextInputTraits
        // These must be stored properties (not computed) so iOS can read them
        // correctly during keyboard configuration with UITextInput.
        var autocorrectionType: UITextAutocorrectionType = .no
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var spellCheckingType: UITextSpellCheckingType = .no
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no
        var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
        var inlinePredictionType: UITextInlinePredictionType = .no
        var mathExpressionCompletionType: UITextMathExpressionCompletionType = .no
        var writingToolsBehavior: UIWritingToolsBehavior = .none
        var keyboardType: UIKeyboardType = .default
        // Keep the last appearance handed to UIKit until an input session is
        // installed or reloaded, so a deferred change remains detectable.
        var keyboardAppearance: UIKeyboardAppearance = .default

        /// Under the terminal keyboard in Glass Bar, UIKit's backdrop takes the terminal
        /// theme's lightness, as the keys on it do. Apple's keyboard keeps the system's.
        var resolvedKeyboardAppearance: UIKeyboardAppearance {
            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            if keyboardAccessoryController?.touchKeyboardDocksGlass == true,
               SettingsStore.shared.value(Settings.Keyboard.touchThemeAware),
               let colors = touchKeyboardThemeColors,
               let surface = EffectiveSurface.resolve(backgroundHex: colors.background) {
                return surface.isLight ? .light : .dark
            }
            #endif
            return .default
        }

        #if targetEnvironment(macCatalyst)
        private enum CatalystNonTextInsert {
            case deleteBackward
            case arrow(String)
            case other(UInt8)
        }

        private func catalystNonTextInsert(_ text: String) -> CatalystNonTextInsert? {
            guard text.unicodeScalars.count == 1,
                  let scalar = text.unicodeScalars.first else {
                return nil
            }

            switch scalar.value {
            case 0x09, 0x0A, 0x0D:
                return nil
            case 0x08, 0x7F:
                return .deleteBackward
            case 0x1C:
                return .arrow(arrowSequence(.keyboardLeftArrow))
            case 0x1D:
                return .arrow(arrowSequence(.keyboardRightArrow))
            case 0x1E:
                return .arrow(arrowSequence(.keyboardUpArrow))
            case 0x1F:
                return .arrow(arrowSequence(.keyboardDownArrow))
            case 0x00..<0x20, 0x80...0x9F:
                return .other(UInt8(scalar.value))
            default:
                return nil
            }
        }
        #endif

        func arrowSequence(_ keyCode: UIKeyboardHIDUsage) -> String {
            let appMode = surface.map { ghostty_surface_cursor_key_mode($0) } ?? false
            switch keyCode {
            case .keyboardUpArrow:
                return appMode ? "\u{1B}OA" : "\u{1B}[A"
            case .keyboardDownArrow:
                return appMode ? "\u{1B}OB" : "\u{1B}[B"
            case .keyboardRightArrow:
                return appMode ? "\u{1B}OC" : "\u{1B}[C"
            case .keyboardLeftArrow:
                return appMode ? "\u{1B}OD" : "\u{1B}[D"
            default:
                return ""
            }
        }
        
        func resetDoubleSpaceTracking() { lastSpaceInsertTime = nil }

        // UIKit can finish a software key or repeat that began before the
        // keyboard moved. Leave physical keys, dictation and Pencil alone.
        var blocksDisplacedKeyboardInput: Bool {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            guard keyboardAccessoryController?.blocksOnscreenKeys == true,
                  dictationDeliveryDepth == 0 else { return false }
            if let context = UITextInputContext.current(),
               context.isHardwareKeyboardInputExpected || context.isDictationInputExpected || context.isPencilInputExpected {
                return false
            }
            return true
            #else
            return false
            #endif
        }

        func clearPendingKeyboardSelections() {
            keyboardExtensionSelection = nil
            writingAssistanceSelection = nil
        }

        func insertText(_ text: String) {
            guard !blocksDisplacedKeyboardInput else {
                clearPendingKeyboardSelections()
                return
            }
            KeyMacroRunner.shared.cancel(on: self)
            // Software-keyboard and input-method text arrives here, not through
            // `pressesBegan`, and the terminal is not a UITextField, so this is
            // the only path that sees it. It has to restart the always-on-display
            // window before any of the early returns below: a suppressed
            // duplicate or a sentinel key is still the user typing.
            noteAlwaysOnDisplayInteraction()
            let extensionSelection = keyboardExtensionSelection
            keyboardExtensionSelection = nil

            // Sentinel key names are not text. Drop before any flag is consumed.
            if let sentinel = KeyCode.sentinelKey(for: text) {
                writingAssistanceSelection = nil
                endDictationSession()
                invalidateWritingAssistance()
                if sentinel == .escape {
                    _ = dismissSessionDiscoveryIfPresented()
                }
                return
            }

            if !TerminalCorrectionContext.isPrintable(text) {
                // Return, Tab and Escape are terminal input, never replacement
                // text for a word UIKit happened to select for QuickType.
                writingAssistanceSelection = nil
                endDictationSession()
                invalidateWritingAssistance()
            }

            // Some software and remote keyboards deliver Escape as text rather
            // than a press or UIKeyCommand. Consume that standalone byte while
            // the discovery picker is visible instead of dismissing then leaking
            // it to the terminal through the generic text path below.
            if text == TerminalSequence.escape, dismissSessionDiscoveryIfPresented() {
                return
            }
            if text == "\n" || text == "\r", retryIfReconnectGaveUp() { return }

            // Skip if we already handled this key in pressesBegan (OPTION+key on Catalyst)
            // The text input system sends composed characters (e.g., 'å' for Option+a) separately
            if didHandleOptionKey {
                didHandleOptionKey = false
                return
            }
            #if targetEnvironment(macCatalyst)
            // Native text repeat can have a different cadence from our timer.
            // A held control-action binding owns every delivery, even when
            // Option normally composes characters instead of acting as Alt.
            if heldOptionSide != .none, text.count == 1,
               TerminalCorrectionContext.isPrintable(text),
               ModTapManager.shared.swapsCommandOption || !inputController.controlCharacterPresses.isEmpty {
                return
            }
            #endif

            // If processKeyPress already handled a session picker digit key, skip insertText.
            if didHandleSessionPickerKey {
                didHandleSessionPickerKey = false
                return
            }

            // Intercept text input when session discovery overlay is visible.
            // Digit keys select a session by matching the session name; other text dismisses.
            if discoveredSessions != nil {
                if text.count == 1,
                   let digit = text.first?.wholeNumberValue,
                   selectSessionByDigit(digit) {
                    return
                }
                // Non-matching text: dismiss overlay, fall through to send to terminal
                dismissSessionDiscovery()
            }

            // Settle or close the session before eligibility is computed so
            // the first key typed after dictation is QuickType-eligible.
            syncDictationSessionWithSignals()
            if dictationDeliveryDepth == 0, correctionContext.plainTextClosesDictation(text) {
                endDictationSession()
            }
            // Typing over a selection replaces it. Return, Tab and control keys
            // never delete it: in a terminal that would run a shortened line.
            if TerminalCorrectionContext.isPrintable(text), let count = keyboardExtensionDeletionCount(extensionSelection) {
                deleteBeforeCaretForKeyboardExtension(count)
            }
            if handleThirdPartyKeyboardInsert(text) { return }
            let assistanceEligible = refreshWritingAssistanceTraits()
            if consumeWritingAssistanceSelection(with: text) { return }
            var finalText = text.precomposedStringWithCanonicalMapping
            #if targetEnvironment(macCatalyst)
            if let nonTextInsert = catalystNonTextInsert(finalText),
               koreanCompositionModel.hasActiveComposition || markedTextString != nil || InputSourceCatalog.catalystCurrentInputSourceHasLanguagePrefix(["ko"]) {
                switch nonTextInsert {
                case .deleteBackward:
                    if !handleKoreanCompositionDeleteIfNeeded() {
                        deleteBackward()
                    }
                case .arrow(let sequence):
                    commitKoreanCompositionIfNeeded(external: false)
                    if let data = sequence.data(using: .utf8) {
                        NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
                        sendUserInput(data)
                    }
                case .other(let byte):
                    commitKoreanCompositionIfNeeded(external: false)
                    NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
                    sendUserInput(Data([byte]))
                }
                return
            }
            #endif

            if handleKoreanCompositionInsertIfNeeded(finalText) {
                return
            }
            commitKoreanCompositionIfNeeded(external: false)

            // An IME can commit directly through insertText instead of
            // unmarkText or replace. Only a confirmed toolbar chord should
            // enter the normal typed-key path with its modifiers intact.
            if markedTextString != nil, hasToolbarShortcutModifier,
               TerminalCorrectionContext.isPrintable(text), !finishMarkedTextCommit(text) {
                return
            }

            let isTypedKey = text.count == 1 && dictationDeliveryDepth == 0 && correctionContext.dictation == nil
                && markedTextString == nil
            if isTypedKey {
                if handleSoftwareKeyShortcut(text, modifiers: activeKeyboardModifiers) {
                    resetDoubleSpaceTracking()
                    keyboardAccessoryController?.clearOneShotModifiers()
                    return
                }
            } else {
                // Any other text commit ends a pending sequence, as a key would.
                KeySequenceTracker.shared.resetIfOwnedBy(self)
            }

            // Apply dictation auto-corrections (e.g., "shell pipe" → "|")
            finalText = applyDictationReplacements(finalText)

            // Notify that input was received (for scroll-to-bottom behavior)
            NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)

            // Handle OPTION+key on Catalyst
            // Behavior depends on optionKeyAsAlt setting:
            // - Alt mode: convert composed character to ESC + base character
            // - Character mode: send OS-translated character as-is (correct for international layouts)
            #if targetEnvironment(macCatalyst)
            if heldOptionSide != .none && text.count == 1 {
                if shouldOptionActAsAlt(),
                   let hidUsage = currentCatalystPressedPrintableHIDUsage(),
                   canEncodeCatalystPrintableKey(hidUsage) {
                    // Alt mode: suppress insertText only when the GCKeyboard path
                    // can encode the physical key. Otherwise fall through so we
                    // don't drop unsupported layout-specific characters.
                    return
                }
                // Character mode: fall through and send OS-translated character as-is
            }
            #endif

            // Double-space-for-period: when enabled, two rapid spaces become ". "
            #if !targetEnvironment(macCatalyst)
            if finalText == " ",
               SettingsStore.shared.value(Settings.Keyboard.doubleSpaceForPeriod),
               let lastSpace = lastSpaceInsertTime,
               Date().timeIntervalSince(lastSpace) < 0.3 {
                lastSpaceInsertTime = nil
                // Delete the previous space from the terminal
                if let del = "\u{7F}".data(using: .utf8) {
                    sendUserInput(del, documentMutation: .backspace(eligible: false))
                }
                // Send ". " to the terminal
                if let data = ". ".data(using: .utf8) {
                    sendUserInput(data, documentMutation: .text(". ", eligible: false))
                }
                return
            }
            lastSpaceInsertTime = (finalText == " ") ? Date() : nil
            #endif

            #if targetEnvironment(macCatalyst)
            if activeKeyboardModifiers.isEmpty, virtualModTapModifier == nil,
               !acceptHardwareText(finalText) { return }
            #endif

            // Track what iOS sent us for UITextInput position tracking.
            // Clear any active marked text since we're committing.
            if markedTextString != nil {
                markedTextString = nil
                markedTextSelectedRange = NSRange(location: NSNotFound, length: 0)
                syncIMEPreedit(nil)
            }

            if (finalText == "\n" || finalText == "\r"),
               (!activeKeyboardModifiers.isEmpty || virtualModTapModifier != nil),
               sendEnterKeyViaGhostty(toolbarModifiers: activeKeyboardModifiers, virtualModifier: virtualModTapModifier) {
                mutateInputDocument(.reset)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.notifyInputDelegateOfExternalChange { /* buffer already reset */ }
                }
                keyboardAccessoryController?.clearOneShotModifiers()
                return
            }

            // Convert newline (\n) to carriage return (\r) for terminal compatibility
            // Virtual keyboard sends \n but terminals expect \r for Enter key
            if finalText == "\n" {
                finalText = "\r"
                mutateInputDocument(.reset)
                // iOS thinks we appended "\n" — defer notification so it re-queries
                // and sees the actual empty state after its own notification cycle completes
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.notifyInputDelegateOfExternalChange { /* buffer already reset */ }
                }
            }
            
            // Apply active toolbar modifiers to the typed character.
            // Route through Ghostty's key encoding pipeline when possible for
            // correct CSI u / kitty protocol support.
            if !activeKeyboardModifiers.isEmpty {
                // A chord names a key: another script's letter is the QWERTY key
                // in its place. A typed key under Command was taken as a
                // shortcut above. Dictation or an input method's commit is
                // text: a one-letter word must not turn into a control key.
                var text = text
                if isTypedKey, let key = PositionalKeyMap.chordKey(
                    for: text, modifiers: activeKeyboardModifiers.uiKeyModifierFlags) {
                    text = key
                    finalText = key
                }
                Ghostty.logger.debug("TerminalView.insertText: Applying modifiers rawValue=\(self.activeKeyboardModifiers.rawValue) to '\(text)'")

                // Ctrl-C: interrupt local shell (matches hardware keyboard behavior in TerminalViewKeyboard.swift)
                #if !targetEnvironment(macCatalyst)
                if activeKeyboardModifiers.contains(.control), text.lowercased() == "c",
                   let localSession = session as? LocalShellSession,
                   !localSession.hasActiveEmbeddedSession {
                    interruptLocalShell(localSession)
                    keyboardAccessoryController?.clearOneShotModifiers()
                    return
                }
                #endif

                // Try routing through Ghostty's key encoder first. Text that
                // gets here under Command was not a chord, so Command is
                // dropped; with nothing left it is plain text for the path below.
                let textModifiers = activeKeyboardModifiers.subtracting(.command)
                if !textModifiers.isEmpty, text.count == 1, let char = text.first,
                   sendViaGhosttyKeyEvent(char, modifiers: textModifiers) {
                    keyboardAccessoryController?.clearOneShotModifiers()
                    return
                }

                // Fallback: manually encode for keys without Ghostty mapping
                // Handle Control modifier
                if activeKeyboardModifiers.contains(.control) {
                    if text.count == 1, let char = text.first {
                        if let asciiValue = char.lowercased().first?.asciiValue,
                           asciiValue >= 97, asciiValue <= 122 {
                            // Ctrl+A through Ctrl+Z map to ASCII 1-26
                            let controlChar = asciiValue - 96
                            finalText = String(UnicodeScalar(controlChar))
                            let upper = char.uppercased()
                            Ghostty.logger.debug("TerminalView.insertText: Converted to Ctrl-\(upper) (ASCII \(controlChar))")
                        } else if let ctrlCode = Self.controlCharacterMap[char] {
                            finalText = String(UnicodeScalar(ctrlCode))
                        }
                    }
                }

                // Handle Shift+Tab → backtab escape sequence
                if activeKeyboardModifiers.contains(.shift) && finalText == "\t" {
                    finalText = "\u{1B}[Z"
                }

                // Handle Shift modifier for regular characters
                if activeKeyboardModifiers.contains(.shift) && finalText != "\t" {
                    finalText = String(finalText.map { Self.shiftedCharacter($0) })
                }

                // Handle Alt modifier (Meta key - prefix with ESC)
                if activeKeyboardModifiers.contains(.alt) {
                    if !finalText.hasPrefix("\u{1B}") {
                        finalText = "\u{1B}" + finalText
                    }
                }

                // Clear one-shot modifiers after applying (locked modifiers persist)
                keyboardAccessoryController?.clearOneShotModifiers()
            }

            // Apply active mod-tap virtual modifier when input is routed through UITextInput.
            // This is primarily a Catalyst fallback for keys that bypass pressesBegan.
            if let virtualModifier = virtualModTapModifier {
                // As above: in a chord a typed letter is its QWERTY key.
                if isTypedKey, let key = PositionalKeyMap.chordKey(
                    for: finalText, modifiers: virtualModifier.uiKeyModifierFlag) {
                    finalText = key
                }
                // Try Ghostty key encoding first for proper protocol support
                if finalText.count == 1, let char = finalText.first {
                    var modTapMods = KeyModifiers()
                    switch virtualModifier {
                    case .control: modTapMods.insert(.control)
                    case .alt: modTapMods.insert(.alt)
                    case .shift: modTapMods.insert(.shift)
                    case .command: modTapMods.insert(.command)
                    }
                    if sendViaGhosttyKeyEvent(char, modifiers: modTapMods) {
                        return
                    }
                }
                // Fallback: manual encoding
                switch virtualModifier {
                case .control:
                    if finalText.count == 1, let char = finalText.first {
                        if let asciiValue = char.lowercased().first?.asciiValue,
                           asciiValue >= 97, asciiValue <= 122 {
                            let controlChar = asciiValue - 96
                            finalText = String(UnicodeScalar(controlChar))
                        } else if let ctrlCode = Self.controlCharacterMap[char] {
                            finalText = String(UnicodeScalar(ctrlCode))
                        }
                    }
                case .alt:
                    if !finalText.hasPrefix("\u{1B}") {
                        finalText = "\u{1B}" + finalText
                    }
                case .shift:
                    finalText = String(finalText.map { Self.shiftedCharacter($0) })
                case .command:
                    break
                }
            }
            
            // Check for Ctrl-C (ASCII 3) and interrupt local shell if applicable
            #if !targetEnvironment(macCatalyst)
            if finalText == "\u{03}", let localSession = session as? LocalShellSession,
               !localSession.hasActiveEmbeddedSession {
                interruptLocalShell(localSession)
                return
            }
            #endif
            
            // Send input to Ghostty which will route it appropriately
            guard let data = finalText.data(using: .utf8) else { return }
            // Explicit deliveries are dictation text. Plain text that survives
            // the boundary check above extends an open session's region.
            let mutation: TerminalCorrectionContext.Mutation = dictationDeliveryDepth > 0
                ? .dictationText(finalText) : .text(finalText, eligible: assistanceEligible)
            sendUserInput(data, documentMutation: mutation)
            touchDictationSession()
        }
        
        func deleteBackward() {
            guard !blocksDisplacedKeyboardInput else {
                clearPendingKeyboardSelections()
                return
            }
            KeyMacroRunner.shared.cancel(on: self)
            // A UIKit suggestion selection is not a remote terminal selection.
            // Backspace must always reach the application's input editor, even
            // after correction invalidation.
            writingAssistanceSelection = nil
            let extensionSelection = keyboardExtensionSelection
            keyboardExtensionSelection = nil
            syncDictationSessionWithSignals()
            let assistanceEligible = refreshWritingAssistanceTraits()
            if handleKoreanCompositionDeleteIfNeeded() {
                return
            }

            if handleThirdPartyKeyboardDelete(extensionSelection) {
                return
            }

            // Command-Delete can be bound, and Delete can end a pending
            // sequence. Dictation's own deletions are neither.
            if dictationDeliveryDepth == 0, correctionContext.dictation == nil,
               handleSoftwareKeyShortcut("\u{7f}", modifiers: activeKeyboardModifiers) {
                keyboardAccessoryController?.clearOneShotModifiers()
                return
            }

            guard acceptHardwareText("\u{7f}", deleting: true) else { return }
            // Reset double-space tracking to avoid false triggers after backspace
            lastSpaceInsertTime = nil

            // Notify that input was received (for scroll-to-bottom behavior)
            NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)

            // Send backspace/delete character (DEL = 0x7F)
            guard let data = "\u{7F}".data(using: .utf8) else { return }
            sendUserInput(data, documentMutation: .backspace(eligible: assistanceEligible))

            // Clear one-shot modifiers (backspace consumes them too)
            keyboardAccessoryController?.clearOneShotModifiers()
        }
        
        func handleSpecialKey(_ key: UIKey, characters: String, modifiers: UIKeyModifierFlags) -> String? {
            // Sentinel characters are a key name; the keyCode branches below
            // still resolve the real key.
            let characters = KeyCode.isUIKeyInputSentinel(characters) ? "" : characters

            // Check for Tab with Shift modifier FIRST (before control character check)
            // iOS converts Shift+Tab to control character 0x19, but we need to catch it as Tab
            if key.keyCode == .keyboardTab && modifiers.contains(.shift) {
                return "\u{1B}[Z" // Shift-Tab (backtab escape sequence)
            }
            
            // Check for forward delete before character fallback. Some iPadOS
            // hardware keyboards expose Forward Delete with a DEL character,
            // so checking `characters` first collapses it into backspace.
            if key.keyCode == .keyboardDeleteForward {
                return "\u{1B}[3~"
            }

            // Check for backspace/delete (DEL = 0x7F)
            if key.keyCode == .keyboardDeleteOrBackspace {
                return "\u{7F}"
            }
            if let char = characters.first, char.unicodeScalars.count == 1 {
                let scalar = char.unicodeScalars.first!
                if scalar.value == 8 {
                    return "\u{7F}"
                }
                if scalar.value == 127 {
                    // Backspace/Delete key
                    return "\u{7F}"
                }
                // Check if the character is already a control character (0x01-0x1F)
                if scalar.value >= 1 && scalar.value <= 31 {
                    // Already a control character, pass it through
                    return String(char)
                }
            }
            
            // Handle Ctrl combinations explicitly
            if modifiers.contains(.control) {
                if let char = characters.lowercased().first {
                    // Ctrl+A through Ctrl+Z map to ASCII 1-26
                    if let asciiValue = char.asciiValue, asciiValue >= 97, asciiValue <= 122 {
                        let controlChar = asciiValue - 96
                        return String(UnicodeScalar(controlChar))
                    }
                }
            }
            
            // Handle arrow keys and navigation keys
            // IMPORTANT: Don't handle keys with Command modifier - return nil to let UIKeyCommand handle them
            // This allows CMD+arrow for split navigation to work properly
            let hasCommand = modifiers.contains(.command)

            // Check cursor key application mode (DECCKM) for arrow key sequences
            // Application mode (smkx set): SS3 format \x1bOX
            // Normal mode (rmkx set): CSI format \x1b[X
            let appMode = surface.map { ghostty_surface_cursor_key_mode($0) } ?? false

            switch key.keyCode {
            // Arrow keys - use SS3 in application mode, CSI in normal mode
            // Option prefix is applied by caller
            // CTRL+arrow is handled by GCKeyboard in KeyboardTracker
            // Shift+arrow goes through UIKeyCommand -> handleArrowKey
            case .keyboardUpArrow:
                if hasCommand { return nil }
                return appMode ? "\u{1B}OA" : "\u{1B}[A"
            case .keyboardDownArrow:
                if hasCommand { return nil }
                return appMode ? "\u{1B}OB" : "\u{1B}[B"
            case .keyboardRightArrow:
                if hasCommand { return nil }
                return appMode ? "\u{1B}OC" : "\u{1B}[C"
            case .keyboardLeftArrow:
                if hasCommand { return nil }
                return appMode ? "\u{1B}OD" : "\u{1B}[D"
            case .keyboardHome:
                return hasCommand ? nil : "\u{1B}[H" // Home
            case .keyboardEnd:
                return hasCommand ? nil : "\u{1B}[F" // End
            case .keyboardPageUp:
                return hasCommand ? nil : "\u{1B}[5~" // Page Up
            case .keyboardPageDown:
                return hasCommand ? nil : "\u{1B}[6~" // Page Down
            case .keyboardDeleteForward:
                return hasCommand ? nil : "\u{1B}[3~" // Delete (forward delete)
            case .keyboardEscape:
                if aiAgentOverlayActive {
                    // If AI Agent is active, Escape should close it
                    NotificationCenter.default.post(name: .toggleAIAgent, object: self)
                    return nil
                }
                return hasCommand ? nil : "\u{1B}" // Escape
            case .keyboardTab:
                return hasCommand ? nil : "\t" // Tab
            default:
                break
            }
            
            return nil
        }
        
        // MARK: - Size Management
        
        /// Updates the PTY/SSH session with the current terminal grid size
        /// Note: Only needed for external I/O mode (SSH, iOS local shell)
        /// In Catalyst PTY mode, Ghostty manages window size internally
        /// `applied` is the grid the IO thread just resized to (pty_resize
        /// action). Without it the surface's requested size is used, which a
        /// queued resize may not have reached yet.
        func updatePTYSize(applied: (rows: UInt16, cols: UInt16, widthPx: UInt16, heightPx: UInt16)? = nil) {
            guard let surfaceSize = surfaceSize else {
                if Self.logFrequentLayout {
                    Ghostty.logger.debug("   surfaceSize is nil, cannot update PTY size")
                }
                return
            }

            // Update spinner width if animating (for responsive joke truncation)
            connectionProgress.updateTerminalWidth(Int(surfaceSize.columns))

            // tmux single-pane window: the pane IS the window, so push this
            // window's per-window tmux size from the pane's OWN grid. This runs
            // after ghostty_surface_set_size, so surfaceSize is fresh — unlike
            // the split container, which would read it before the child re-laid
            // out on a bounds-only change (rotation, sidebar/tab-bar). Multi-pane
            // windows are driven by the container instead. Respect the
            // background-suppression gates (as the PTY path below does) so a
            // transient size during a scene transition isn't sent; the
            // controller dedups so repeated calls don't storm the command channel.
            if let binding = tmuxPaneBinding {
                if !surfaceController.sizeUpdatesSuppressed,
                   !tmuxPaneRetired,  // a dying pane must not size the window
                   let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface),
                   controller.isActive,
                   controller.isSolePane(windowId: binding.windowId, paneId: binding.paneId) {
                    // Pin THIS window's size with its own per-window entry (base
                    // AND font-overridden windows), so it stays independent of
                    // every other window.
                    controller.pushWindowSize(
                        windowId: binding.windowId,
                        cols: surfaceSize.columns,
                        rows: surfaceSize.rows)
                    // A BASE-font, ACTIVE sole pane also refreshes the global client
                    // size (its grid IS the base viewport) — the fallback for
                    // windows with no per-window entry yet, so a just-reattached /
                    // never-visited window doesn't revert to a stale (narrow) size.
                    if controller.isActiveWindow(windowId: binding.windowId),
                       controller.overrideFontSize(forWindowId: binding.windowId) == nil {
                        controller.pushGlobalClientSize(
                            cols: surfaceSize.columns,
                            rows: surfaceSize.rows)
                    }
                }
                return
            }

            // In PTY mode (Catalyst local shell), session is nil and Ghostty handles sizing internally
            guard let session = session else {
                // Expected for Catalyst PTY mode - no action needed
                return
            }

            // A Rex pane's held output waits for the terminal to reach a
            // grid. This report says one was applied, but a later one may
            // have been since, so the terminal is asked where it is now.
            // Ahead of the checks below, which skip a size already sent on.
            if let rex = session as? RexPaneSession {
                if rex.output.isHolding { confirmRexTerminalGrid(for: rex) }
                // A pinned grid and a late acknowledgement of a superseded
                // layout can confirm the parser, but cannot size the block.
                guard herdrTargetGrid == nil else { return }
                if let applied, applied.cols != surfaceSize.columns || applied.rows != surfaceSize.rows { return }
            }

            // If the session instance changed (e.g., reconnect), resend size even if unchanged.
            let sessionID = ObjectIdentifier(session as AnyObject)
            let gridSize = applied.map { (rows: $0.rows, cols: $0.cols) }
                ?? (rows: surfaceSize.rows, cols: surfaceSize.columns)
            // Rex also reports its full slot while pinned. Only its resize
            // queue sees both sources and can deduplicate them correctly.
            let gridChanged = surfaceController.shouldSendPTYSize(for: sessionID, gridSize: gridSize)
            if !gridChanged, !(session is RexPaneSession) {
                // Debug log for cursor position bug investigation
                Ghostty.logger.debug("updatePTYSize: skipped (cache hit) \(gridSize.rows)x\(gridSize.cols)")
                return
            }

            // Suppress PTY size updates during background transitions to prevent
            // cursor corruption. Two gates:
            //   - `suppressPTYSizeUpdates` is the per-terminal flag set by
            //     pauseReconnectionUI / cleared by clearSizeSuppression.
            //   - `Ghostty.isAppBackgroundedAtomic` is the synchronous global
            //     gate flipped at the entry of handleAppBackgrounded — closes
            //     the window between scenePhase=.background and the deferred
            //     performBackgroundTransition where iOS's scene-update may
            //     relayout views (App Switcher snapshot / Stage Manager /
            //     rotation) and produce intermediate-dim SIGWINCH that wedges
            //     the shell at the wrong size until a manual resize.
            if surfaceController.sizeUpdatesSuppressed {
                Ghostty.logger.info("updatePTYSize: SUPPRESSED during background transition \(gridSize.rows)x\(gridSize.cols)")
                return
            }

            if gridChanged {
                let lastSizeStr = surfaceController.lastSentPTYGridDescription
                Ghostty.logger.info("updatePTYSize: SENDING resize \(lastSizeStr) -> \(gridSize.rows)x\(gridSize.cols)")
                invalidateWritingAssistance()
            }

            let scale = contentScaleFactor
            let size = bounds.size

            let ptySize = TerminalPTY.TerminalSize(
                rows: gridSize.rows,
                cols: gridSize.cols,
                pixelWidth: applied?.widthPx ?? UInt16(size.width * scale),
                pixelHeight: applied?.heightPx ?? UInt16(size.height * scale)
            )
            do {
                try session.setSize(ptySize)
                if gridChanged { surfaceController.markPTYSizeSent(gridSize) }
                if gridChanged, Self.logFrequentLayout {
                    Ghostty.logger.debug("   Sent size update to session: \(ptySize.rows)x\(ptySize.cols)")
                }
            } catch {
                Ghostty.logger.error("   Failed to set session size: \(error)")
            }
        }

        var shouldUseOutputCoalescer: Bool {
            // Multiplexer streams drive pane rendering. Herdr already frames
            // synchronized output; batching it again adds latency to typed echo.
            if tmuxController != nil || herdrController != nil || isMultiplexerPane || isHerdrCorePane || isRexPane { return false }
            switch connectionConfig {
            case .ssh, .local:
                return true
            default:
                return false
            }
        }

        private func updateOutputCoalescingState() {
            outputPipeline.updateOutputCoalescingState(
                shouldUseOutputCoalescer: shouldUseOutputCoalescer,
                isMouseCaptured: isMouseCaptured,
                fdConfigured: slaveFd >= 0
            )
        }

        func noteUserInputForOutputCoalescing() {
            outputPipeline.noteUserInputForOutputCoalescing(
                shouldUseOutputCoalescer: shouldUseOutputCoalescer,
                fdConfigured: slaveFd >= 0
            ) { [weak self] in
                guard let self else { return }
                self.updateOutputCoalescingState()
            }
        }

        /// Updates the mouse capture state and publishes changes.
        /// Called from handleScrollbar() and scroll events to detect mode changes.
        func updateMouseCaptureState() {
            if let state = herdrEndpointPane {
                if isMouseCaptured != state.capturesMouse { isMouseCaptured = state.capturesMouse }
                return
            }
            guard let surface = surface else {
                if isMouseCaptured {
                    isMouseCaptured = false
                }
                return
            }
            let captured = ghostty_surface_mouse_captured(surface)
            if isMouseCaptured != captured {
                isMouseCaptured = captured
            }
        }

        func sizeDidChange(_ size: CGSize) {
            if size != writingAssistanceSize {
                writingAssistanceSize = size
                invalidateWritingAssistance()
            }
            surfaceController.sizeDidChange(size)
        }
        
        /// Returns `true` when `focused == true` and `becomeFirstResponder()`
        /// succeeded synchronously (meaning UIKit already auto-resigned the
        /// previous first responder). Callers use this to decide whether
        /// `skipResign` is safe when unfocusing the old terminal.
        @discardableResult
        override func focusDidChange(_ focused: Bool, skipResign: Bool = false) -> Bool {
            if !focused { herdrEndpointPane?.cancelInteraction() }
            #if os(iOS) && !targetEnvironment(macCatalyst)
            if focused && !iPadVisorController.permitsFocus(self) { return false }
            #endif

            invalidateWritingAssistance(resetDocument: true)
            // Update mouse capture state when focus changes to ensure scroll handling
            // has accurate state for this terminal (fixes split view mouse capture scrolling)
            updateMouseCaptureState()

            // Drive the iOS status-bar "scroll to top" gesture: only the single
            // globally-focused pane should opt in, otherwise the system finds
            // multiple eligible scroll views and does nothing. Setting it here
            // (for both focus and unfocus) keeps exactly one enabled across
            // splits and tab switches, since both transitions route through here.
            #if !targetEnvironment(macCatalyst)
            enclosingScrollView?.scrollsToTop = focused
            #endif

            if focused {
                // Increment GLOBAL version to invalidate any pending async focus operations
                // across ALL terminals (not just this one). Only increment when focusing so
                // that unfocusing the old terminal doesn't invalidate the new terminal's
                // async fallback.
                let capturedVersion = MainView.incrementFocusGeneration()
                guard windowIsActiveForFocus() else {
                    Ghostty.logger.info("focusDidChange(true): Window inactive, deferring focus")
                    applyGhosttyFocus(false)
                    syncSelectionHandlesForSurfaceActivity()
                    return false
                }

                // Clear any desktop notifications for this terminal when it gains focus
                if !notificationIdentifiers.isEmpty {
                    NotificationManager.shared.removeNotifications(identifiers: Array(notificationIdentifiers))
                    notificationIdentifiers.removeAll()
                }

                // Set Ghostty focus immediately if surface exists
                // This is independent of UIKit first responder - we want the cursor
                // to appear focused even before becomeFirstResponder() succeeds
                if surface != nil {
                    Ghostty.logger.debug("focusDidChange(true): Setting Ghostty focus immediately")
                    applyGhosttyFocus(true)
                } else {
                    Ghostty.logger.debug("focusDidChange(true): No surface yet, will set focus in didMoveToWindow")
                }

                // Attempt UIKit focus - defer only if necessary
                if window != nil {
                    // View is in window, try synchronous focus
                    let result = becomeFirstResponder()
                    Ghostty.logger.debug("focusDidChange(true): becomeFirstResponder() = \(result)")
                    if result {
                        syncSelectionHandlesForSurfaceActivity()
                        // Acquiring first responder already installs the input
                        // views. Reloading here repeats the keyboard handoff.
                        return true
                    }
                }

                // Fallback: defer to next run loop with global version check.
                // Return false because becomeFirstResponder() hasn't happened yet —
                // the old terminal must still explicitly resign.
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    // Check GLOBAL version - any focus change anywhere will invalidate this
                    guard MainView.focusGeneration == capturedVersion else {
                        Ghostty.logger.debug("Skipping stale becomeFirstResponder (version \(capturedVersion) != \(MainView.focusGeneration))")
                        return
                    }
                    guard self.isLogicallyFocused else {
                        Ghostty.logger.debug("Skipping async becomeFirstResponder - not logically focused")
                        return
                    }
                    if self.window != nil && !self.isFirstResponder {
                        let result = self.becomeFirstResponder()
                        Ghostty.logger.info("focusDidChange async: becomeFirstResponder() = \(result)")
                        self.syncSelectionHandlesForSurfaceActivity()
                    }
                }
                return false
            } else {
                Ghostty.logger.debug("focusDidChange(false): Unfocusing terminal")
                if keyboardToolbarCollapsed {
                    keyboardToolbarCollapsed = false
                }
                applyGhosttyFocus(false)
                syncSelectionHandlesForSurfaceActivity()
                #if targetEnvironment(macCatalyst)
                clearCursorRegistration()
                #endif
                if !skipResign {
                    // Ghostty focus is synced via resignFirstResponder() override
                    resignFirstResponder()
                }
                return true
            }
        }
    }
}

// MARK: - TerminalKeyboardAccessoryHost

extension Ghostty.TerminalView: TerminalKeyboardAccessoryHost {
    var keyboardHostView: UIView { self }
    var keyboardIsFirstResponder: Bool { isFirstResponder }
    var keyboardAIAgentOverlayActive: Bool { aiAgentOverlayActive }
    var keyboardToolbarOnlyMode: Bool { toolbarOnlyMode }
    var keyboardHostBottomUnderlap: CGFloat { bottomUnderlap }

    @discardableResult
    func keyboardBecomeFirstResponder() -> Bool {
        becomeFirstResponder()
    }

    @discardableResult
    func keyboardResignFirstResponder() -> Bool {
        resignFirstResponder()
    }

    var keyboardHideIntentWindow: UIWindow? { window }

    func keyboardSetPinHint(shown: Bool) {
        if state.showsKeyboardPinHint != shown { state.showsKeyboardPinHint = shown }
    }

    func keyboardSetSoftwareKeyboardRequested(_ requested: Bool) {
        // TerminalView switches between the system keyboard and its empty
        // toolbar-only input view through `inputView` + `reloadInputViews()`.
        // The shared controller performs that reload after updating its mode.
    }

    func keyboardReloadInputViews() {
        reloadInputViews()
    }

    func keyboardInvalidateKeyCommands() {
        invalidateKeyCommands()
    }

    func keyboardDidFinishAnimationLayout() {
        // Give SwiftUI's final keyboard padding a turn to reach UIKit before
        // flushing the resize skipped during the animation. Reconcile both
        // inset and size, in the same order as a normal layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil,
                  !KeyboardTracker.shared.isHoldingResizesForKeyboard,
                  !self.surfaceController.sizeUpdatesSuppressed else { return }
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        // Reconcile the stable input-mode reservation after any keyboard state
        // changes delivered during the animation.
        keyboardAccessoryController.refreshBottomSafeAreaStrip()
        #endif
        #if !os(visionOS)
        // Flush any input-view reload we deferred while the keyboard animated.
        flushPendingInputViewReloadIfNeeded()
        #endif
    }

    func keyboardUpdateAccessoryForTraitCollection() {
        keyboardAccessory?.updateSizes(keyboardSizes)
    }

    func keyboardPaste() {
        paste(nil)
    }

    func toggleComposeOverlay() {
        if state.showComposeOverlay {
            becomeFirstResponder()
        }
        state.showComposeOverlay.toggle()
    }

    func keyboardToggleCompose() {
        toggleComposeOverlay()
    }

    func keyboardToggleMouseCapture() {
        toggleMouseReporting()
    }

    func keyboardToggleTrackpadCursor() {
        toggleTrackpadCursor()
    }

    func keyboardToggleBrightnessHUD() {
        toggleBrightnessHUD()
    }
}

// MARK: - GhosttyActionDelegate

extension Ghostty.TerminalView: GhosttyActionDelegate {
    func handleTitleChange(_ title: String) {
        if isHerdrPane {
            handleHerdrTitleChange(title)
            return
        }
        // Title-only output raises no content edge, so it reports its own
        // activity.
        AgentAttentionCenter.shared.noteTitleActivity(terminal: self)
        // While backgrounded, cache directly into sessionProvidedTitle (and
        // notify AgentAttentionCenter) without arming a RunLoop debounce timer
        // or mutating @Observable state.
        if Ghostty.isAppBackgroundedAtomic {
            titleChangeTimer?.invalidate()
            titleChangeTimer = nil
            pendingTitleChange = nil
            applyCoalescedTitleChange(title)
            return
        }
        // Coalesce rapid title changes (0.075s, like macOS): the latest title
        // applies once no newer one arrived for that long. A burst moves the
        // deadline and shares one timer instead of replacing it per title.
        pendingTitleChange = title
        titleChangeDeadline = ProcessInfo.processInfo.systemUptime + Self.titleChangeQuietInterval
        if titleChangeTimer == nil {
            armTitleChangeTimer(after: Self.titleChangeQuietInterval)
        }
    }

    private func armTitleChangeTimer(after delay: TimeInterval) {
        titleChangeTimer = Timer.scheduledTimer(
            withTimeInterval: delay,
            repeats: false
        ) { [weak self] _ in
            // Timer fires on the run loop that scheduled it (main).
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.titleChangeTimer = nil
                let remaining = self.titleChangeDeadline - ProcessInfo.processInfo.systemUptime
                if remaining > 0.001 {
                    self.armTitleChangeTimer(after: remaining)
                    return
                }
                guard let title = self.pendingTitleChange else { return }
                self.pendingTitleChange = nil
                self.applyCoalescedTitleChange(title)
            }
        }
    }

    private func applyCoalescedTitleChange(_ title: String) {
        let signpost = TmuxPipelineSignposts.begin("osc.title")
        defer { TmuxPipelineSignposts.end("osc.title", signpost) }
        if suppressesTitleUpdate() {
            Ghostty.logger.debug("Swallowed transient mid-switch title: \(title)")
            return
        }
        if consumesCommandEcho(title) {
            Ghostty.logger.debug("Swallowed command-echo title: \(title)")
            return
        }
        // Always cache the session-provided title so foreground replay has it.
        // Agent identity/state from title rules (cheap, no screen
        // read); works while backgrounded so codex's "Action
        // Required" title can notify.
        AgentAttentionCenter.shared.noteTitleChanged(terminal: self, title: title)
        // Skip the `@Observable` write while the resume gate is up. The atomic
        // (not UIApplication state) is canonical because the gate stays
        // true through the deferred-resume window, after applicationState
        // has already flipped to .active. replayCachedSessionStateOnForeground()
        // pushes the cached value into `state.title` on resume.
        state.applySessionTitle(title, isBackgrounded: Ghostty.isAppBackgroundedAtomic)
    }

    func handleCommandFinished(exitCode: Int?, duration: TimeInterval) {
        #if targetEnvironment(macCatalyst)
        if session is CatalystLocalShellSession, restoredLocalMultiplexerAttachment == nil {
            localMultiplexerTrackingRevision &+= 1
            localMultiplexerAttachment = nil
            LocalMultiplexerTracker.shared.refresh()
        }
        #endif
        noteForegroundCommandFinished()
        // A program that exited (or a new prompt) keeps only finished OSC 7501
        // results. Emptying them releases the pane only after the exit below
        // is credited to the agent still holding it.
        let hadProgramStatus = !programStatusRecords.records.isEmpty
        programStatusRecords.dropUnfinished()
        if hadProgramStatus, ProgramStatusDebugLogger.shared.isEnabled {
            ProgramStatusDebugLogger.shared.event(
                "RECORDS", "pane=\(uuid) command finished, dropped unfinished -> \(programStatusRecords.logDescription)")
        }
        if !programStatusRecords.records.isEmpty { syncProgramStatus() }
        // OSC 133 shell integration: exit code + wall time for the agent
        // inbox (failed/done rows, agent-exit identity clearing).
        AgentAttentionCenter.shared.commandFinished(
            paneUUID: uuid, exitCode: exitCode, duration: duration)
        if hadProgramStatus, programStatusRecords.records.isEmpty { syncProgramStatus() }
    }

    /// A program that reported OSC 7501 status is gone without clearing it
    /// (agy reports idle as it exits): the same rule as a new prompt, for
    /// panes whose shell sends no OSC 133.
    func dropProgramStatusLeftBehind(_ why: String) {
        let before = programStatusRecords.records.count
        programStatusRecords.dropUnfinished()
        guard programStatusRecords.records.count != before else { return }
        if ProgramStatusDebugLogger.shared.isEnabled {
            ProgramStatusDebugLogger.shared.event(
                "RECORDS", "pane=\(uuid) \(why), dropped unfinished -> \(programStatusRecords.logDescription)")
        }
        syncProgramStatus()
    }

    func handlePwdChange(_ reported: String) {
        // Decode OSC 7/file URLs at the point where all pwd sources converge.
        let pwd = WorkingDirectoryURI.path(reported)
        let target = TerminalConnectionOwner.targetKey(for: connectionConfig)
        guard state.applySessionWorkingDirectory(
            pwd,
            targetKey: target,
            isBackgrounded: Ghostty.isAppBackgroundedAtomic
        ) else { return }
        // Keep connectionConfig in sync (mirrors onWorkingDirectoryChange callback)
        if case .local = connectionConfig {
            connectionConfig = .local(workingDirectory: pwd)
        }
        AgentAttentionCenter.shared.notePwdChanged(terminal: self)
        Ghostty.logger.info("PWD changed: \(pwd)")
    }

    /// Pushes cached title/pwd/health into the `@Observable` properties that were
    /// suppressed while the app was backgrounded. Call from the scene-phase
    /// transition back to `.active` (see `MainViewLifecycle.handleAppForegrounded`).
    /// Runs before SwiftUI's first post-resume render so stale values never
    /// reach the UI.
    func replayCachedSessionStateOnForeground() {
        if isHerdrPane {
            publishHerdrTitle(immediate: true)
        }
        if let replayedPwd = state.replayCachedSessionStateOnForeground(skipTitleReplay: isHerdrPane) {
            if case .local = connectionConfig {
                connectionConfig = .local(workingDirectory: replayedPwd)
            }
        }
        refreshPanePresentationTitle(immediate: true)
    }

    /// Applies a new connection-health value with the cache + skip-while-backgrounded
    /// + replay pattern used by `title` and `pwd`. Equality-guarded to avoid
    /// redundant `@Observable` invalidations when the SSH health monitor reports
    /// the same state on consecutive ticks.
    @MainActor
    func applyConnectionHealth(_ health: ConnectionHealth?) {
        let inQuietWindow = BisectFlags.gate2_connectionHealth && Ghostty.isInResumeHealthQuietWindowAtomic
        if !state.applyConnectionHealth(
            health,
            isBackgrounded: Ghostty.isAppBackgroundedAtomic,
            inQuietWindow: inQuietWindow
        ) {
            LifecycleDebugLogger.shared.bumpSuppression("gate2_connectionHealth")
        }
    }
    
    func handleBell() {
        ringBell()
    }

    /// This pane, or its tmux -CC gateway, is replaying output we forced.
    var isReplayingForcedOutput: Bool {
        if TerminalBellSuppressor.isSuppressed(uuid) { return true }
        guard let parentUUID = tmuxPaneBinding?.parentUUID else { return false }
        return TerminalBellSuppressor.isSuppressed(parentUUID)
    }

    /// The one bell sink: sound, haptic, and the `.bellTriggered` post that
    /// drives the tab wiggle. A suppressed bell does none of the three —
    /// see `TerminalBellSuppressor` for why a reattach's bells are noise.
    ///
    /// A tmux -CC pane also honors its gateway's suppression: the gateway's
    /// reattach replays into pane surfaces, which the session driving that
    /// reattach has no reference to. `parentUUID` is the gateway's stable
    /// identity, so this is safe against the `parentSurface` ABA problem.
    func ringBell() {
        guard !isReplayingForcedOutput else { return }
        let preset = SoundManager.shared.bellPreset
        if preset.includesHaptic {
            triggerHapticFeedback()
        }
        SoundManager.shared.playBellSound()
        NotificationCenter.default.post(name: .bellTriggered, object: self)
    }

    func handleSurfaceContentChanged() {
        surfaceContentSerial &+= 1
        AgentAttentionCenter.shared.noteContentChanged(terminal: self)
        noteLocalForegroundMayHaveChanged()
        #if canImport(FluidAudio) && !CHINA_BUILD
        DictationController.shared.contentChanged(in: self)
        #endif
        if let binding = tmuxPaneBinding,
           let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface) {
            controller.notePaneContentChanged()
        }
        if selectionHandlesVisible || selectionMenuTarget != nil { syncSelectionHandles() }
    }
    
    func handleSelectionChanged() {
        syncSelectionHandles()
    }

    func handlePTYResize(rows: Int, cols: Int, widthPx: Int, heightPx: Int) {
        let grid = (rows: UInt16(clamping: rows), cols: UInt16(clamping: cols))
        updatePTYSize(applied: (
            rows: grid.rows, cols: grid.cols,
            widthPx: UInt16(clamping: widthPx), heightPx: UInt16(clamping: heightPx)))
        // Releases the layout-deferred replay once its own grid is applied.
        surfaceController.notePtyResizeApplied(rows: grid.rows, cols: grid.cols)
        // The reflow moved the text under the handles.
        syncSelectionHandles()
    }

    func handleCellSizeChange(width: CGFloat, height: CGFloat) {
        let metricsChanged = cellSize != CGSize(width: width, height: height)
        Ghostty.logger.info("Cell size changed: \(width)x\(height)")
        if metricsChanged {
            self.cellSize = CGSize(width: width, height: height)
        }
        guard !isTmuxDetachInProgress else { return }

        // Cell size change means the grid dimensions (rows/cols) have changed
        // even though the framebuffer pixel dimensions are the same.
        // Clear the framebuffer cache to force a full resize, which will:
        // 1. Call ghostty_surface_set_size() to recalculate the grid
        // 2. Call updatePTYSize() to notify the PTY/shell of new dimensions
        // A font change too small to alter the cells has nothing to report.
        surfaceController.invalidateCachedSize(keepingSentGrid: !metricsChanged)
        sizeDidChange(bounds.size)

        // A tmux pane has no PTY, so updatePTYSize is a no-op; instead the
        // window's per-window tmux size must be re-pushed now that its grid
        // changed. Drive the active window's container layout, which recomputes
        // and sends `refresh-client -C @win:WxH`. Only the active tab pushes, so
        // other windows are untouched. This is the single chokepoint for every
        // cell-size change (keyboard, pinch, and the Settings font path).
        if isTmuxPane {
            NotificationCenter.default.post(name: .terminalLayoutInvalidation, object: nil)
        } else if isHerdrPane, !usesHerdrFallbackScrolling, metricsChanged {
            // Resizing this view alone preserves the provisional frame that
            // was chosen before its surface existed. The host must recompute
            // the frame (and split ratios) using the new cell dimensions.
            enclosingSplitHost?.herdrSurfaceMetricsDidChange()
        } else if isRexPane, metricsChanged {
            // The host sizes a pane another client's grid rules by its cells.
            enclosingSplitHost?.setNeedsLayout()
        }
    }
    
    func handleRendererHealth(healthy: Bool) {
        self.healthy = healthy
        Ghostty.logger.info("Renderer health: \(healthy)")
    }
    
    func handleMouseShape(shape: Int) {
        #if targetEnvironment(macCatalyst)
        let newCursor = nsCursorForShape(shape)
        currentCursor = newCursor

        // If mouse is currently inside the view, update the displayed cursor
        if isMouseInsideView, let cursorToken {
            CatalystCursorCoordinator.shared.ensure(
                cursorToken,
                cursor: newCursor,
                priority: .terminal
            )
        }
        #endif

        Ghostty.logger.debug("Mouse shape changed: \(shape)")
    }

    #if targetEnvironment(macCatalyst)
    /// Maps Ghostty mouse shape values to NSCursor instances
    private func nsCursorForShape(_ shape: Int) -> NSCursor {
        let ghosttyShape = ghostty_action_mouse_shape_e(rawValue: UInt32(shape))

        switch ghosttyShape {
        case GHOSTTY_MOUSE_SHAPE_DEFAULT:
            return .arrow
        case GHOSTTY_MOUSE_SHAPE_TEXT:
            return .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER:
            return .pointingHand
        case GHOSTTY_MOUSE_SHAPE_GRAB:
            return .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING:
            return .closedHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR:
            return .crosshair
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED:
            return .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT:
            return .iBeamCursorForVerticalLayout
        case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU:
            return .contextualMenu
        case GHOSTTY_MOUSE_SHAPE_E_RESIZE:
            return .resizeRight
        case GHOSTTY_MOUSE_SHAPE_W_RESIZE:
            return .resizeLeft
        case GHOSTTY_MOUSE_SHAPE_N_RESIZE:
            return .resizeUp
        case GHOSTTY_MOUSE_SHAPE_S_RESIZE:
            return .resizeDown
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE:
            return .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE:
            return .resizeUpDown
        default:
            // For any unhandled shapes, default to I-beam (text cursor)
            return .iBeam
        }
    }
    #endif

    func handleMouseVisibility(visible: Bool) {
        #if targetEnvironment(macCatalyst)
        guard isLogicallyFocused, windowIsActiveForFocus(), isMouseInsideView else { return }
        // Implement hide-while-typing: hide cursor when typing, reveal on mouse move
        if visible {
            NSCursor.unhide()
        } else {
            NSCursor.setHiddenUntilMouseMoves(true)
        }
        #endif

        Ghostty.logger.debug("Mouse visibility changed: \(visible)")
    }

    func handleDesktopNotification(title: String?, body: String?) {
        Ghostty.logger.info("handleDesktopNotification called: title=\(title ?? "nil"), body=\(body ?? "nil")")

        // Skip if terminal notifications are disabled
        guard NotificationManager.shared.terminalNotificationsEnabled else {
            Ghostty.logger.debug("Skipping desktop notification - notifications disabled")
            return
        }

        // Need tab ID to schedule notification for navigation on click
        guard let tabID = containingTabID else {
            Ghostty.logger.warning("Cannot schedule desktop notification - no containing tab ID")
            return
        }

        // Skip if terminal is focused - no need to notify about something user is already looking at
        // (check after other guards so we can see in logs if this is the issue)
        guard !isLogicallyFocused || !windowIsActiveForFocus() else {
            Ghostty.logger.debug("Skipping desktop notification - terminal is focused and window is active")
            return
        }

        Task { @MainActor in
            // Request permission lazily if not yet determined
            var settings = await UNUserNotificationCenter.current().notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                let granted = await NotificationManager.shared.requestPermissions()
                if !granted {
                    Ghostty.logger.info("Desktop notification permission denied")
                    return
                }
                // Re-fetch settings after permission request
                settings = await UNUserNotificationCenter.current().notificationSettings()
            }

            // Check authorization after potential permission request
            guard settings.authorizationStatus == .authorized ||
                  settings.authorizationStatus == .provisional else {
                Ghostty.logger.debug("Desktop notification skipped - not authorized (status=\(settings.authorizationStatus.rawValue))")
                return
            }

            // Subtitle: the terminal title if set via OSC, else the host name.
            // While backgrounded the latest title is only cached, not published.
            let liveTitle = self.userOverrideTitle == nil
                ? (self.sessionProvidedTitle ?? self.title)
                : self.title
            let subtitle = liveTitle != "ghostty" ? liveTitle : self.connectionConfig.hostDisplayName

            if let identifier = NotificationManager.shared.scheduleTerminalNotification(
                title: title ?? "Terminal",
                body: body ?? "",
                subtitle: subtitle,
                tabID: tabID,
                surfaceID: self.uuid
            ) {
                self.notificationIdentifiers.insert(identifier)
                Ghostty.logger.info("Scheduled desktop notification: \(identifier)")
            }
        }
    }
    
    func handleScrollbar(total: UInt64, offset: UInt64, len: UInt64) {
        if herdrEndpointPane != nil { return }
        // While multiplexer tracking owns the scrollbar values, drop
        // native callbacks (which fire for the alt screen the multiplexer
        // is on, with useless at-bottom values that would clobber the
        // multiplexer state). Still sync mouse-capture state so a
        // multiplexer exit reaching here gets observed — that didSet path
        // can flip multiplexerScrollActive off (via the observer's
        // reset → apply(nil) chain), in which case we want to fall
        // through and apply THIS callback's native values rather than
        // dropping them.
        if multiplexerScrollActive {
            updateMouseCaptureState()
            if multiplexerScrollActive {
                return
            }
        }

        let viewportChanged = scrollbarOffset != offset || scrollbarLen != len

        scrollbarTotal = total
        scrollbarOffset = offset
        scrollbarLen = len

        // Check mouse capture state when scrollback changes
        // This catches mode changes during terminal output (e.g., vim startup)
        updateMouseCaptureState()

        if viewportChanged {
            // Keep the selection handles pinned to the (now-moved) selection
            // instead of tearing them down. This covers auto-scroll during a
            // handle drag, the snap-to-bottom when exiting scroll mode, and live
            // output. updateSelectionHandlePositions hides the handles only when
            // the selection has scrolled entirely off-screen, and no-ops while
            // they're already hidden during an active scroll gesture (so the
            // post-scroll sync still re-shows them). Blindly hiding here used to
            // race the post-scroll re-show: the snap-to-bottom viewport change
            // could arrive after the handles were restored and hide them again.
            updateSelectionHandlePositions()
        }

        updateScrollIndicatorLayout()
        let revealScrollIndicator = Date().timeIntervalSinceReferenceDate <= scrollIndicatorRevealDeadline
        scrollIndicatorRevealDeadline = 0
        updateScrollIndicatorVisibility(animated: true, reveal: revealScrollIndicator)

        // Notify TerminalScrollView of scrollbar updates
        NotificationCenter.default.post(
            name: .ghosttyDidUpdateScrollbar, object: self,
            userInfo: [ScrollbarUpdateKey.revealsIndicator: revealScrollIndicator])
    }

    private var isMultiplexerScrollAlternateScreenActive: Bool {
        TerminalScrollbarAvailabilityPolicy.allowsMultiplexerScrollTrackingOnScreen(
            isMosh: connectionConfig.isMosh,
            isSurfaceAlternateActive: surface.map { ghostty_surface_is_alternate_active($0) } ?? false
        )
    }

    /// Re-reads active-screen scrollback geometry and mouse-capture state
    /// directly from the live Ghostty surface so a scrollbar callback dropped
    /// while occluded or during a mailbox burst cannot leave UIScrollView on
    /// a stale range.
    func synchronizeScrollbarFromSurfaceIfNeeded(notify: Bool = true) {
        guard herdrEndpointPane == nil,
              tmuxPaneBinding == nil,
              let surface else { return }
        // Refresh capture state before checking multiplexerScrollActive: if
        // tmux/zellij released mouse capture while this tab was hidden, the
        // observer resets here and clears multiplexerScrollActive so we can
        // immediately overwrite its stale pre-tracking snapshot with the
        // live surface's actual scrollback range.
        updateMouseCaptureState()
        let isAlternate = ghostty_surface_is_alternate_active(surface)
        if multiplexerScrollActive, !isMultiplexerScrollAlternateScreenActive {
            multiplexerScrollObserver?.reset()
        }
        guard !multiplexerScrollActive else { return }

        var raw = ghostty_action_scrollbar_s()
        let displaySample: (total: UInt64, offset: UInt64, len: UInt64)?
        if !isAlternate, ghostty_surface_display_scrollbar(surface, &raw) {
            displaySample = (total: raw.total, offset: raw.offset, len: raw.len)
        } else {
            displaySample = nil
        }
        let surfaceRows = ghostty_surface_size(surface).rows
        guard let live = TerminalScrollbarAvailabilityPolicy.resolvedLiveScrollbar(
            isAlternateScreen: isAlternate,
            displayScrollbar: displaySample,
            surfaceRows: surfaceRows
        ) else { return }

        let changed = scrollbarTotal != live.total
            || scrollbarOffset != live.offset
            || scrollbarLen != live.len
        guard changed else { return }

        let viewportChanged = scrollbarOffset != live.offset || scrollbarLen != live.len
        scrollbarTotal = live.total
        scrollbarOffset = live.offset
        scrollbarLen = live.len

        if viewportChanged {
            updateSelectionHandlePositions()
        }
        updateScrollIndicatorLayout()
        updateScrollIndicatorVisibility(animated: false, reveal: false)

        if notify {
            NotificationCenter.default.post(
                name: .ghosttyDidUpdateScrollbar, object: self,
                userInfo: [ScrollbarUpdateKey.revealsIndicator: false])
        }
    }

    /// Apply a multiplexer-derived scrollbar sample (or clear it). Maps the
    /// multiplexer's `(oy, history)` semantics into Ghostty's `(total,
    /// offset_from_top, len)` model and writes them into
    /// scrollbarTotal/Offset/Len so TerminalScrollView's existing
    /// handleScrollbarUpdate path sizes the document and flashes
    /// UIScrollView's native scroll indicator.
    func applyMultiplexerScrollSample(_ sample: Ghostty.MultiplexerScrollIndicatorObserver.Sample?) {
        guard herdrEndpointPane == nil else { return }
        guard let sample = sample else {
            // Tracking ended. Restore the pre-tracking native scrollbar
            // state so TerminalScrollView resizes its document view back
            // to the correct primary-screen geometry. If no snapshot
            // exists (first run, or the snapshot was already consumed),
            // clear to 0 — the next native handleScrollbar callback will
            // repopulate.
            if let snapshotTotal = nativeScrollbarSnapshotTotal {
                scrollbarTotal = snapshotTotal
                scrollbarOffset = nativeScrollbarSnapshotOffset ?? 0
                scrollbarLen = nativeScrollbarSnapshotLen ?? 0
            } else {
                scrollbarTotal = 0
                scrollbarOffset = 0
                scrollbarLen = 0
            }
            nativeScrollbarSnapshotTotal = nil
            nativeScrollbarSnapshotOffset = nil
            nativeScrollbarSnapshotLen = nil
            multiplexerScrollActive = false
            NotificationCenter.default.post(name: .ghosttyDidUpdateScrollbar, object: self)
            return
        }

        // A copy-mode position indicator rendered into OUR surface is evidence
        // this pane is a multiplexer the app does not drive: control mode
        // projects panes onto their own surfaces and never paints this chrome
        // here. This is the late fallback for a multiplexer the user started
        // by hand, which no by-construction site can know about.
        //
        // Deliberately NOT conditioned on the pane having no agent yet: by the
        // time anyone scrolls, the agent is usually already identified, and
        // that is precisely the pane whose completion inferences need
        // correcting. Refused only for surfaces the app already drives as
        // tmux -CC. (id=agent-attention-raw-mux)
        if tmuxPaneBinding == nil, tmuxController == nil {
            bindRawMultiplexer(sample.source.multiplexerType, sessionName: nil)
        }

        let viewportRows = sample.viewportRows
        guard viewportRows > 0, sample.history > 0 else { return }

        // Checked addition. The observer already caps `history` to a sane
        // value, so this is belt-and-braces — but UInt64.max + viewportRows
        // would otherwise trap.
        let (total, overflow) = sample.history.addingReportingOverflow(viewportRows)
        guard !overflow else { return }

        // First sample of this tracking session: snapshot native scrollbar
        // values so apply(nil) can restore them when tracking ends. Native
        // handleScrollbar callbacks during tracking are dropped (they fire
        // for the alt screen and are useless), so snapshotting at first
        // sample is the only chance we get.
        if nativeScrollbarSnapshotTotal == nil {
            nativeScrollbarSnapshotTotal = scrollbarTotal
            nativeScrollbarSnapshotOffset = scrollbarOffset
            nativeScrollbarSnapshotLen = scrollbarLen
        }

        let len = viewportRows
        let maxOffset = total > len ? total - len : 0
        let offset = min(sample.history > sample.oy ? sample.history - sample.oy : 0, maxOffset)

        applyExternalScrollbar(total: total, offset: offset, len: len)
    }

    /// Shared indicator sink. Endpoint metadata must never bind the pane to
    /// the raw tmux/zellij text detector merely to borrow its scrollbar UI.
    func applyHerdrEndpointScroll(_ scroll: HerdrEndpointSurface.Scroll?) {
        applyExternalScrollbar(total: scroll?.total ?? 0, offset: scroll?.top ?? 0, len: scroll?.viewport_rows ?? 0)
        if scroll == nil { multiplexerScrollActive = false }
        updateScrollIndicatorLayout()
        updateScrollIndicatorVisibility(animated: true, reveal: Date().timeIntervalSinceReferenceDate <= scrollIndicatorRevealDeadline)
    }

    private func applyExternalScrollbar(total: UInt64, offset: UInt64, len: UInt64) {
        let changed = scrollbarTotal != total || scrollbarOffset != offset || scrollbarLen != len || !multiplexerScrollActive
        scrollbarTotal = total
        scrollbarOffset = offset
        scrollbarLen = len
        // Only flip on transitions. @Published emits per-assignment even
        // when the value is unchanged, and downstream sinks (e.g. the
        // indicator pulse timer) would churn at sample rate (~30 Hz).
        if !multiplexerScrollActive {
            multiplexerScrollActive = true
        }
        if changed { NotificationCenter.default.post(name: .ghosttyDidUpdateScrollbar, object: self) }
    }

    func handleProgressReport(_ report: Ghostty.Action.ProgressReport) {
        // OSC 9;4 replaces whatever OSC 7501 progress was showing.
        programStatusOwnsProgress = false
        applyProgressReport(report)
    }

    private func applyProgressReport(_ report: Ghostty.Action.ProgressReport) {
        state.applyProgressReport(report, isBackgrounded: Ghostty.isAppBackgroundedAtomic)
        if !Ghostty.isAppBackgroundedAtomic {
            Ghostty.logger.debug("Progress report updated: state=\(report.state), progress=\(report.progress?.description ?? "nil")")
        }
    }

    func handleProgramStatus(_ report: Ghostty.Action.ProgramStatus) {
        if ShellProgramReports.owns(id: report.id) {
            applyShellProgramReport(report)
            return
        }
        // A Rex pane follows its server's records, which also see reports
        // sent before this client attached and the server's own removals.
        if isRexPane { return }
        // A clear with no id removes every record, the shell's included.
        if report.state == .clear, report.id.isEmpty {
            clearShellProgramReports()
        }
        programStatusRecords.apply(report)
        if ProgramStatusDebugLogger.shared.isEnabled {
            ProgramStatusDebugLogger.shared.event(
                "RECORDS", "pane=\(uuid) applied id=\"\(report.id)\" -> \(programStatusRecords.logDescription)")
        }
        syncProgramStatus()
    }

    /// Pushes the pane's most urgent OSC 7501 record to the progress
    /// indicator and the agent inbox.
    func syncProgramStatus() {
        let summary = programStatusRecords.summary
        if ProgramStatusDebugLogger.shared.isEnabled {
            ProgramStatusDebugLogger.shared.event(
                "RECORDS", "pane=\(uuid) summary: \(summary?.logDescription ?? "nil")")
        }

        if let summary, summary.state == .working, let progress = summary.progress {
            programStatusOwnsProgress = true
            applyProgressReport(.init(state: .set, progress: progress))
        } else if programStatusOwnsProgress {
            programStatusOwnsProgress = false
            applyProgressReport(.init(state: .remove, progress: nil))
        }

        AgentAttentionCenter.shared.applyProgramStatus(
            terminal: self,
            status: summary?.attentionStatus,
            app: summary?.app,
            message: summary?.msg)
    }

    // MARK: - Search Delegate

    func handleStartSearch(_ startSearch: Ghostty.Action.StartSearch) {
        if searchState != nil {
            // Same shortcut that opened search now dismisses it.
            closeSearch()
        } else {
            searchState = Ghostty.SearchState(from: startSearch)
            enclosingTerminalScrollView?.placeImageStack()
        }
        Ghostty.logger.info("Search started with needle: \(startSearch.needle ?? "(empty)")")
    }

    func handleEndSearch() {
        searchState = nil
        enclosingTerminalScrollView?.placeImageStack()
        Ghostty.logger.info("Search ended")
        
        // Restore focus to terminal
        self.becomeFirstResponder()
    }

    func handleSearchTotal(_ total: UInt?) {
        searchState?.total = total
        Ghostty.logger.debug("Search total: \(total?.description ?? "nil")")
    }

    func handleSearchSelected(_ selected: UInt?) {
        searchState?.selected = selected
        Ghostty.logger.debug("Search selected: \(selected?.description ?? "nil")")
    }

    func handleMouseOverLink(url: String?) {
        lastProbedLinkURL = url
    }

    // MARK: - Search Helpers

    /// Perform a search with the given needle
    func performSearch(_ needle: String) {
        performActionAsync("search:\(needle)")
    }

    /// Navigate to the next or previous search match
    func navigateSearch(direction: String) {
        performActionAsync("navigate_search:\(direction)")
    }

    /// Close the search and clear highlights
    func closeSearch() {
        performActionAsync("end_search")
    }

    /// Perform a binding action on this surface
    /// - Parameter action: The action string (e.g., "scroll_to_row:100", "select_all")
    /// - Returns: True if the action was performed successfully
    func performAction(_ action: String) -> Bool {
        if herdrEndpointPane?.action(action) == true { return true }
        invalidateWritingAssistance()
        guard let surface = surface else { return false }
        let len = action.utf8CString.count
        if len == 0 { return false }
        enclosingTerminalScrollView?.beginScrollNavigation(action)
        let performed = action.withCString { cString in
            ghostty_surface_binding_action(surface, cString, UInt(len - 1))
        }

        if performed {
            if action == "select_all" {
                enclosingTerminalScrollView?.discardParkedSelection()
                enclosingTerminalScrollView?.recordParkedSelectAllEnd()
            }
            noteSelectionClearing(action)
            scheduleSelectionHandleSync(afterGhosttyAppTick: true)
        }

        return performed
    }

    func noteUserScrollForScrollIndicator() {
        cancelHerdrReturnToLive()
        scrollIndicatorRevealDeadline = Date().timeIntervalSinceReferenceDate + 1.0
    }

    private func updateScrollIndicatorLayout() {
        guard let indicator = scrollIndicator else { return }

        // Only update layout when the indicator should be visible.
        let isAtBottom = scrollbarOffset + scrollbarLen >= scrollbarTotal
        guard scrollbarTotal != 0, !isAtBottom else { return }

        // Calculate scroll indicator position and size, above any band drawn
        // under the toolbar and keyboard.
        let viewHeight = bounds.height - reservedKeyboardInset
        let indicatorWidth: CGFloat = 4
        let inset: CGFloat = 2

        // Calculate proportional position and size
        let proportion = Float(scrollbarLen) / Float(scrollbarTotal)
        let indicatorHeight = max(CGFloat(proportion) * viewHeight, 30) // Minimum 30pt height

        let scrollPosition = Float(scrollbarOffset) / Float(scrollbarTotal)
        let indicatorY = CGFloat(scrollPosition) * (viewHeight - indicatorHeight)

        let newFrame = CGRect(
            x: bounds.width - indicatorWidth - inset,
            y: indicatorY,
            width: indicatorWidth,
            height: indicatorHeight
        )

        if indicator.frame != newFrame {
            UIView.performWithoutAnimation {
                indicator.frame = newFrame
            }
        }
    }

    private func updateScrollIndicatorVisibility(animated: Bool, reveal: Bool) {
        guard let indicator = scrollIndicator else { return }

        let isAtBottom = scrollbarOffset + scrollbarLen >= scrollbarTotal
        // Hide scroll indicator when mouse is captured (tmux, vim mouse mode).
        // In multiplexer scroll mode the native UIScrollView indicator
        // (driven by TerminalScrollView via multiplexerScrollActive) is
        // what shows instead.
        let shouldBeVisible = scrollbarTotal != 0 && !isAtBottom && !isMouseCaptured
            && !nativeScrollIndicatorActive
        let targetAlpha: CGFloat = shouldBeVisible ? 1 : 0

        if !shouldBeVisible {
            scrollIndicatorHideWorkItem?.cancel()
            scrollIndicatorHideWorkItem = nil
        }

        guard reveal || !shouldBeVisible else { return }

        if indicator.alpha != targetAlpha {
            let changeAlpha = { indicator.alpha = targetAlpha }
            if animated {
                UIView.animate(withDuration: 0.2, animations: changeAlpha)
            } else {
                UIView.performWithoutAnimation(changeAlpha)
            }
        }

        if shouldBeVisible {
            scheduleScrollIndicatorAutoHide()
        }
    }

    private func scheduleScrollIndicatorAutoHide() {
        scrollIndicatorHideWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self, let indicator = self.scrollIndicator else { return }
            UIView.animate(withDuration: 0.5) {
                indicator.alpha = 0
            }
        }

        scrollIndicatorHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
    }
}

// MARK: - Pane Presentation

extension Ghostty.TerminalView {
    /// Keep split chrome and pane-level agent cards on a stable, non-empty
    /// title without changing the existing tab-title rules.
    func refreshPanePresentationTitle(immediate: Bool = false) {
        let resolved: String
        if let rexPaneLabel {
            resolved = rexPaneLabel
        } else if let override = userOverrideTitle?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            resolved = override
        } else {
            let live = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !TabModel.shouldUseFallbackTitle(live),
               !Self.isInternalTmuxPaneTitle(live) {
                resolved = live
            } else if tmuxPaneBinding != nil {
                let reportedTitle = tmuxReportedPaneTitle?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let currentCommand = tmuxReportedCurrentCommand?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !reportedTitle.isEmpty,
                   !TabModel.shouldUseFallbackTitle(reportedTitle),
                   !Self.isInternalTmuxPaneTitle(reportedTitle) {
                    resolved = reportedTitle
                } else if !currentCommand.isEmpty {
                    resolved = currentCommand
                } else {
                    // Never expose tmux's internal `%123` pane identifier.
                    // Split consumers add a stable visual ordinal
                    // ("Terminal 1") until tmux metadata arrives.
                    resolved = "Terminal"
                }
            } else {
                switch connectionConfig {
                case .local:
                    resolved = "Terminal"
                default:
                    // Host name, as the tab shows it: no "roam " prefix.
                    let displayName = connectionConfig.hostDisplayName
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    resolved = displayName.isEmpty ? "Terminal" : displayName
                }
            }
        }

        if Ghostty.isAppBackgroundedAtomic {
            state.presentationTitleTimer?.invalidate()
            state.presentationTitleTimer = nil
            state.presentationTitleThrottle.reset()
            return
        }

        if immediate {
            state.presentationTitleTimer?.invalidate()
            state.presentationTitleTimer = nil
            state.presentationTitleThrottle.recordImmediatePublication(
                at: ProcessInfo.processInfo.systemUptime
            )
            if presentation.title != resolved {
                presentation.title = resolved
            }
            return
        }

        ensurePresentationScrollActivityObserver()
        let decision = state.presentationTitleThrottle.submit(
            resolved,
            currentPublished: presentation.title,
            now: ProcessInfo.processInfo.systemUptime,
            isScrolling: TerminalScrollActivity.isActive
        )
        applyPresentationTitleDecision(decision)
    }

    private func ensurePresentationScrollActivityObserver() {
        guard state.presentationScrollActivityObserver == nil else { return }
        state.presentationScrollActivityObserver = NotificationCenter.default.addObserver(
            forName: TerminalScrollActivity.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !TerminalScrollActivity.isActive else { return }
                self.state.presentationTitleThrottle.noteScrollingEnded()
                if self.state.presentationTitleThrottle.hasPendingValue {
                    self.flushPendingPanePresentationTitle()
                }
            }
        }
    }

    private func flushPendingPanePresentationTitle() {
        guard !Ghostty.isAppBackgroundedAtomic else {
            state.presentationTitleTimer?.invalidate()
            state.presentationTitleTimer = nil
            state.presentationTitleThrottle.reset()
            return
        }
        let decision = state.presentationTitleThrottle.pollDue(
            currentPublished: presentation.title,
            now: ProcessInfo.processInfo.systemUptime,
            isScrolling: TerminalScrollActivity.isActive
        )
        applyPresentationTitleDecision(decision)
    }

    private func applyPresentationTitleDecision(_ decision: TerminalTitlePublicationThrottle.Decision) {
        switch decision {
        case .noop:
            if !state.presentationTitleThrottle.hasPendingValue {
                state.presentationTitleTimer?.invalidate()
                state.presentationTitleTimer = nil
            }
        case .publishNow(let next):
            state.presentationTitleTimer?.invalidate()
            state.presentationTitleTimer = nil
            if presentation.title != next {
                presentation.title = next
            }
        case .scheduleAfter(let delay):
            state.presentationTitleTimer?.invalidate()
            let timer = Timer(timeInterval: max(0.005, delay), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.state.presentationTitleTimer = nil
                    self.flushPendingPanePresentationTitle()
                }
            }
            state.presentationTitleTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private static func isInternalTmuxPaneTitle(_ title: String) -> Bool {
        let compact = title
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
        guard compact.hasPrefix("pane%") else { return false }
        return Int(compact.dropFirst("pane%".count)) != nil
    }
}

// MARK: - Ghostty Key Event Routing

extension Ghostty.TerminalView {
    func sendEnterKeyViaGhostty(modifiers: UIKeyModifierFlags) -> Bool {
        sendKeyViaGhostty(
            keyCode: .keyboardReturnOrEnter,
            action: .press,
            modifiers: modifiers
        )
    }

    func sendEnterKeyViaGhostty(
        toolbarModifiers: KeyModifiers = [],
        virtualModifier: ModTapModifier? = nil
    ) -> Bool {
        var modifiers = toolbarModifiers.uiKeyModifierFlags
        if let virtualModifier {
            modifiers.insert(virtualModifier.uiKeyModifierFlag)
        }

        return sendEnterKeyViaGhostty(modifiers: modifiers)
    }

    /// Routes a modified key press through Ghostty's key encoding pipeline
    /// (`ghostty_surface_key`) instead of manually building escape sequences.
    /// This enables proper CSI u / kitty protocol encoding for keys like
    /// Ctrl+;, Ctrl+-, Ctrl+Shift+- that have no legacy control character.
    ///
    /// - Parameters:
    ///   - char: The character being pressed (lowercase for letters)
    ///   - modifiers: Active keyboard modifiers from toolbar
    /// - Returns: `true` if the key was handled via Ghostty, `false` if no mapping exists
    func sendViaGhosttyKeyEvent(_ char: Character, modifiers: KeyModifiers, shifted: Character? = nil) -> Bool {
        let lookupChar = char.lowercased().first ?? char
        var mappedUsage = Self.characterHIDUsageMap[lookupChar]
        // § stays on the text fallback except in a Command chord, which has none.
        if mappedUsage == nil, lookupChar == "§", modifiers.contains(.command) {
            mappedUsage = .keyboardNonUSBackslash
        }
        guard let hidUsage = mappedUsage else { return false }
        let mods = Self.ghosttyMods(modifiers)

        // Build the text payload: apply shift transformation so legacy mode
        // sends the correct character (e.g., 'A' instead of 'a').
        let shiftActive = modifiers.contains(.shift)
        let effectiveChar = shiftActive ? shifted ?? Self.shiftedCharacter(char) : char
        // Ghostty's legacy encoding types the text of a Command chord on iOS,
        // so the chord goes without it. herdr encodes chords from the key.
        let text = modifiers.contains(.command) && herdrEndpointPane == nil ? nil : String(effectiveChar)

        // Determine the unshifted codepoint (what the key produces without Shift)
        let unshiftedCodepoint = lookupChar.unicodeScalars.first?.value ?? 0

        guard sendKeyViaGhostty(
            keyCode: hidUsage,
            action: .press,
            mods: mods,
            consumedMods: shiftActive && text != nil ? .shift : [],
            text: text,
            unshiftedCodepoint: unshiftedCodepoint
        ) else { return false }

        // Also send a release event so Ghostty doesn't think the key is held.
        _ = sendKeyViaGhostty(keyCode: hidUsage, action: .release, mods: mods)

        return true
    }

    private static func ghosttyMods(_ modifiers: KeyModifiers) -> Ghostty.Input.Mods {
        var mods = Ghostty.Input.Mods.none
        if modifiers.contains(.control) { mods.insert(.ctrl) }
        if modifiers.contains(.shift) { mods.insert(.shift) }
        if modifiers.contains(.alt) { mods.insert(.alt) }
        if modifiers.contains(.command) { mods.insert(.cmd) }
        return mods
    }

    private static let modifierKeyCodes: Set<UIKeyboardHIDUsage> = [
        .keyboardLeftControl, .keyboardRightControl, .keyboardLeftShift, .keyboardRightShift,
        .keyboardLeftAlt, .keyboardRightAlt, .keyboardLeftGUI, .keyboardRightGUI, .keyboardCapsLock,
    ]

    /// Route a key through Ghostty's encoder via `ghostty_surface_key()`.
    /// For modifier shortcuts (Ctrl/Alt/Cmd), text=nil lets Ghostty encode from keycode.
    /// Maps UIKeyboardHIDUsage → native macOS CGKeyCode (what Ghostty core expects).
    @discardableResult
    func sendKeyViaGhostty(
        keyCode: UIKeyboardHIDUsage,
        action: Ghostty.Input.Action,
        mods: Ghostty.Input.Mods,
        consumedMods: Ghostty.Input.Mods = .none,
        text: String? = nil,
        unshiftedCodepoint: UInt32 = 0
    ) -> Bool {
        noteUserInput(endsOneShotKeyboard: action != .release)
        endDictationSession()
        invalidateWritingAssistance(resetDocument: unattributedInputLosesCaret)
        // Covered herdr gateway: Ghostty would encode straight into the hidden
        // shell. Escape already detached upstream; swallow the rest as handled.
        if coversGatewayShell { return true }
        if let state = herdrEndpointPane {
            emitAfterDictation { _ in
                state.sendKey(keyCode, action: action, mods: mods,
                              text: text.flatMap { KeyCode.isUIKeyInputSentinel($0) ? nil : $0 }, unshifted: unshiftedCodepoint)
            }
            return true
        }
        guard surface != nil else { return false }
        guard let nativeKeycode = Ghostty.Input.nativeKeyCode(for: keyCode) else { return false }

        // A UIKit sentinel is a key name, not text.
        let text = text.flatMap { KeyCode.isUIKeyInputSentinel($0) ? nil : $0 }

        if isRexPane, takeRexBoundKey(
            hidUsage: keyCode.rawValue, action: action, mods: mods, consumedMods: consumedMods,
            text: text, unshiftedCodepoint: unshiftedCodepoint) {
            return true
        }

        let event = Ghostty.Input.KeyEvent(
            nativeKeyCode: nativeKeycode,
            action: action,
            text: text,
            mods: mods,
            consumedMods: consumedMods,
            unshiftedCodepoint: unshiftedCodepoint
        )
        // Releases and lone modifiers encode nothing in the legacy protocol;
        // only presses that can carry input arm a receipt for the next write.
        let mayCarryInput = action != .release && !Self.modifierKeyCodes.contains(keyCode)
        emitAfterDictation { view in
            guard let surface = view.surface else { return }
            view.noteTypingPredictionKey(mayCarryInput: mayCarryInput)
            event.withCValue { ghostty_surface_key(surface, $0) }
            // A Rex pane's keys go to its server, except what the surface's
            // own bindings took or input-suppression checks (read-only mode,
            // VT Keyboard Action Mode, exited child) blocked. No surface is
            // read for it: a binding that closes the pane counts, whenever
            // the surface goes.
            if view.isRexPane, !ghostty_last_key_taken_by_binding() {
                view.sendRexKey(
                    hidUsage: keyCode.rawValue, action: action, mods: mods, consumedMods: consumedMods,
                    text: text, unshiftedCodepoint: unshiftedCodepoint)
            }
        }
        return true
    }

    /// Convenience: build Ghostty mods from UIKeyModifierFlags.
    @discardableResult
    func sendKeyViaGhostty(
        keyCode: UIKeyboardHIDUsage,
        action: Ghostty.Input.Action,
        modifiers: UIKeyModifierFlags
    ) -> Bool {
        let mods = ghosttyInputMods(from: modifiers)
        return sendKeyViaGhostty(keyCode: keyCode, action: action, mods: mods)
    }

    /// Look up the native macOS CGKeyCode for a HID usage code.
    func cgKeyCode(for hidUsage: UIKeyboardHIDUsage) -> UInt32? {
        Ghostty.Input.nativeKeyCode(for: hidUsage)
    }
}

// MARK: - KeyboardButtonDelegate

extension Ghostty.TerminalView: KeyboardButtonDelegate {
    func keyPressed(_ key: String, modifiers: KeyModifiers) {
        keyPressed(key, modifiers: modifiers, shifted: nil)
    }

    /// `shifted` is the touch keyboard layout's Shift output for a letter; nil keeps US casing.
    func keyPressed(_ key: String, modifiers: KeyModifiers, shifted: Character?) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard keyboardAccessoryController?.blocksOnscreenKeys != true else { return }
        #endif
        KeyMacroRunner.shared.cancel(on: self)
        // Debug logging
        Ghostty.logger.debug("TerminalView.keyPressed: key=\(key), modifiers rawValue=\(modifiers.rawValue)")

        // A UIKit sentinel is a key name, not text.
        guard !KeyCode.isUIKeyInputSentinel(key) else { return }

        // A chord names a key: another script's letter is the QWERTY key in its
        // place, as a hardware keyboard's key code already makes it.
        let chordKey = PositionalKeyMap.chordKey(for: key, modifiers: modifiers.uiKeyModifierFlags)
        let key = chordKey ?? key
        let shifted = chordKey == nil ? shifted : nil

        // Accessory keys bypass UIKit's normal keyboard insertion path. Notify
        // the text system after shifted input so one-shot software Shift is
        // consumed while Caps Lock remains latched.
        if modifiers.contains(.shift), KeyboardTracker.shared.isSoftwareKeyboardVisible {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.notifyInputDelegateOfExternalChange { }
            }
        }

        // When Compose overlay is active, route printable keys to the compose text view.
        // Modified keys (Ctrl/Alt/Cmd) and escape sequences still go to the terminal.
        if showComposeOverlay, let composeTV = activeComposeTextView {
            let hasModifier = modifiers.contains(.control) || modifiers.contains(.alt) || modifiers.contains(.command)
            if !hasModifier && key.count == 1 && !key.hasPrefix("\u{1B}") {
                let effectiveKey = modifiers.contains(.shift)
                    ? String(shifted ?? Self.shiftedCharacter(key.first!))
                    : key
                composeTV.insertText(effectiveKey)
                return
            }
            if !hasModifier && key == "\t" {
                composeTV.insertText("\t")
                return
            }
        }

        commitKoreanCompositionIfNeeded(external: true)

        // The on-screen keyboard toolbar and visionOS ornament bypass UIKit's
        // hardware-key paths. Treat their semantic Escape key like hardware
        // Escape regardless of any sticky toolbar modifiers.
        if key == TerminalSequence.escape, dismissSessionDiscoveryIfPresented() {
            return
        }

        // A toolbar or terminal-keyboard key can be a shortcut too.
        if handleSoftwareKeyShortcut(key, modifiers: modifiers) { return }

        // Notify that input was received (for scroll-to-bottom behavior)
        NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)

        if (key == "\r" || key == "\n"),
           !modifiers.isEmpty,
           sendEnterKeyViaGhostty(toolbarModifiers: modifiers) {
            notifyInputDelegateOfExternalChange {
                mutateInputDocument(.reset)
            }
            return
        }

        // For single-character keys with modifiers, route through Ghostty's key
        // encoding pipeline. This produces correct output for all keyboard protocol
        // modes (legacy, fixterms/CSI u, kitty) and handles keys like Ctrl+;,
        // Ctrl+-, Ctrl+Shift+- that have no legacy control character mapping.
        // Ctrl-C: interrupt local shell (matches hardware keyboard behavior in TerminalViewKeyboard.swift)
        #if !targetEnvironment(macCatalyst)
        if modifiers.contains(.control), key.count == 1, key.lowercased() == "c",
           let localSession = session as? LocalShellSession,
           !localSession.hasActiveEmbeddedSession {
            interruptLocalShell(localSession)
            return
        }
        #endif

        if !modifiers.isEmpty, key.count == 1, let char = key.first {
            if sendViaGhosttyKeyEvent(char, modifiers: modifiers, shifted: shifted) {
                return
            }
        }

        if !modifiers.isEmpty, let usage = Self.navigationKeyHIDUsageMap[key]
            ?? Self.softwareFunctionKeyNumber(key).flatMap({ Self.softwareFunctionKeyUsage($0) }) {
            let mods = Self.ghosttyMods(modifiers)
            if sendKeyViaGhostty(keyCode: usage, action: .press, mods: mods) {
                _ = sendKeyViaGhostty(keyCode: usage, action: .release, mods: mods)
                return
            }
        }

        // Fallback: manually build escape sequences for keys that don't have
        // a Ghostty key mapping (e.g., multi-byte escape sequences for arrows)
        // or when the surface is unavailable.
        var keySequence = key

        // Handle DECCKM mode for arrow keys (before modifier processing)
        // Only convert plain arrows - modified arrows keep CSI format
        let applicationMode = surface.map { ghostty_surface_cursor_key_mode($0) } ?? false
        if modifiers.isEmpty,
           key.count == 3,
           key.hasPrefix("\u{1B}["),
           let direction = key.last,
           "ABCD".contains(direction),
           applicationMode {
            // Convert CSI to SS3: \e[A -> \eOA
            keySequence = "\u{1B}O\(direction)"
        }

        // Modified arrow and navigation keys: xterm `1;{param}X` or `{n};{param}~`
        // where param = 1 + Shift(1) + Alt(2) + Ctrl(4). Cmd maps to the Alt bit,
        // matching the previous Cmd+arrow behavior.
        if !modifiers.isEmpty,
           key.hasPrefix("\u{1B}["),
           let finalByte = key.last,
           (key.count == 3 && "ABCDHF".contains(finalByte))
            || (finalByte == "~" && Self.navigationKeyHIDUsageMap[key] != nil) {
            var param = 1
            if modifiers.contains(.shift) { param += 1 }
            if modifiers.contains(.alt) || modifiers.contains(.command) { param += 2 }
            if modifiers.contains(.control) { param += 4 }
            keySequence = finalByte == "~"
                ? "\(key.dropLast());\(param)~"
                : "\u{1B}[1;\(param)\(finalByte)"
        }

        // Handle modifiers for special keys
        // Shift+Tab → backtab escape sequence
        if modifiers.contains(.shift) && key == "\t" {
            keySequence = "\u{1B}[Z"
        }

        // Shift modifier for regular single characters
        if modifiers.contains(.shift) && key.count == 1 && key != "\t" {
            keySequence = shifted.map(String.init) ?? String(key.map { Self.shiftedCharacter($0) })
        }

        // Control modifier
        if modifiers.contains(.control) {
            if key.count == 1, let char = key.first {
                if let asciiValue = char.lowercased().first?.asciiValue,
                   asciiValue >= 97, asciiValue <= 122 {
                    // Ctrl+A through Ctrl+Z map to ASCII 1-26
                    let controlChar = asciiValue - 96
                    keySequence = String(UnicodeScalar(controlChar))
                } else if let ctrlCode = Self.controlCharacterMap[char] {
                    keySequence = String(UnicodeScalar(ctrlCode))
                }
            }
        }

        // Alt modifier (Meta key)
        if modifiers.contains(.alt) {
            // Alt sends ESC prefix for most keys
            if !key.hasPrefix("\u{1B}") {
                keySequence = "\u{1B}" + keySequence
            }
        }

        // Send to session
        guard let data = keySequence.data(using: .utf8) else {
            Ghostty.logger.error("TerminalView: Failed to encode keySequence to UTF-8")
            return
        }
        Ghostty.logger.debug("TerminalView: Sending sequence bytes: \(data.hexDescription)")
        sendUserInput(data)
    }

    func sendRawData(_ data: Data) {
        commitKoreanCompositionIfNeeded(external: true)
        if data.count == 1, data.first == 0x1B, dismissSessionDiscoveryIfPresented() {
            return
        }
        NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
        Ghostty.logger.debug("TerminalView: Sending raw data (\(data.count) bytes)")
        sendUserInput(data)
    }

    /// Keep raw sequence steps behind encoded combos in Ghostty's I/O queue.
    /// Sending straight to the session could overtake an asynchronous key write.
    func sendSequenceData(_ data: Data) {
        // Text ends a pending shortcut prefix, as typing it would.
        KeySequenceTracker.shared.resetIfOwnedBy(self)
        // Preserve semantic Escape handling (discovery dismissal/gateway detach).
        if coversGatewayShell
            || (data == Data([0x1B]) && (discoveredSessions != nil
                || tmuxController?.isActive == true || isTmuxGatewaySurfaceActive)) {
            sendRawData(data)
            return
        }
        // A Rex pane's encoded keys and pastes skip Ghostty's queue, so its bytes do too.
        guard !isRexPane, surface != nil || herdrEndpointPane != nil else { sendRawData(data); return }
        if !hasUserTyped { hasUserTyped = true }
        commitKoreanCompositionIfNeeded(external: true)
        NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
        noteUserInput()
        endDictationSession()
        invalidateWritingAssistance(resetDocument: unattributedInputLosesCaret)
        if let state = herdrEndpointPane {
            emitAfterDictation { _ in state.sendText(String(decoding: data, as: UTF8.self)) }
            return
        }
        emitAfterDictation { view in
            guard let surface = view.surface else { return }
            view.clearSelectionForTyping(isEscape: data == Data([0x1B]))
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                ghostty_surface_send_input(surface, base.assumingMemoryBound(to: CChar.self), UInt(data.count))
            }
        }
    }

    /// Custom-key combos go through Ghostty so kitty/CSI u modes keep Shift
    /// (Ctrl+Shift+[ under Neovim). Cmd combos are offered to the app's shortcuts,
    /// as from the toolbar's own Cmd key; other single combos never match one.
    func sendKeyCombo(_ combo: SequenceStep.KeyCombo) -> Bool {
        var modifiers = combo.keyModifiers

        commitKoreanCompositionIfNeeded(external: true)
        pasteIsLate = false
        isSendingKeyCombo = true
        defer { isSendingKeyCombo = false }
        if handleSoftwareKeyShortcut(combo.key.input, modifiers: modifiers) { return true }

        // Arrows and function keys take their bytes from the running program's modes.
        var isCursorOrFunctionKey = false
        if case .special(let key) = combo.key { isCursorOrFunctionKey = key.isCursorOrFunctionKey }
        guard !combo.modifiers.isEmpty || isCursorOrFunctionKey, !combo.modifiers.contains(.cmd) else { return false }
        // A lone-ESC combo (Shift+Esc, Ctrl+[) keeps the raw path's discovery
        // dismissal and herdr/tmux gateway detach.
        if combo.terminalData() == Data([0x1B]),
           discoveredSessions != nil || coversGatewayShell
            || tmuxController?.isActive == true || isTmuxGatewaySurfaceActive { return false }

        var char: Character?
        var usage: UIKeyboardHIDUsage?
        switch combo.key {
        case .letter(let c), .digit(let c), .symbol(let c):
            var key = c.lowercased().first ?? c
            #if !targetEnvironment(macCatalyst)
            // Keep the local shell's Ctrl-C on its existing raw path.
            if key == "c", modifiers.contains(.control), let localSession = session as? LocalShellSession,
               !localSession.hasActiveEmbeddedSession { return false }
            #endif
            // A shifted symbol is its base key plus Shift, as on hardware.
            if let base = HardwareKeyboardText.unshiftedCharacter(key) {
                key = base
                modifiers.insert(.shift)
            }
            guard Self.characterHIDUsageMap[key] != nil else { return false }
            char = key
        case .special(.space): char = " "
        case .special(.returnKey): usage = .keyboardReturnOrEnter
        case .special(.tab): usage = .keyboardTab
        case .special(.escape): usage = .keyboardEscape
        case .special(.backspace): usage = .keyboardDeleteOrBackspace
        case .special(.delete): usage = .keyboardDeleteForward
        case .special(.arrowUp): usage = .keyboardUpArrow
        case .special(.arrowDown): usage = .keyboardDownArrow
        case .special(.arrowLeft): usage = .keyboardLeftArrow
        case .special(.arrowRight): usage = .keyboardRightArrow
        case .special(.home): usage = .keyboardHome
        case .special(.end): usage = .keyboardEnd
        case .special(.pageUp): usage = .keyboardPageUp
        case .special(.pageDown): usage = .keyboardPageDown
        case .special(.insert): usage = .keyboardInsert
        case .special(let key): usage = key.functionNumber.flatMap { Self.softwareFunctionKeyUsage($0) }
        }

        NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
        if !hasUserTyped { hasUserTyped = true }
        if let char { return sendViaGhosttyKeyEvent(char, modifiers: modifiers) }
        guard let usage else { return false }
        let mods = Self.ghosttyMods(modifiers)
        guard sendKeyViaGhostty(keyCode: usage, action: .press, mods: mods) else { return false }
        _ = sendKeyViaGhostty(keyCode: usage, action: .release, mods: mods)
        return true
    }

    func sendPaste(_ text: String) -> Bool {
        pasteIsLate = false
        return insertPastedText(text, recordHistory: false)
    }

    var canReceiveMacro: Bool { window != nil }
}
