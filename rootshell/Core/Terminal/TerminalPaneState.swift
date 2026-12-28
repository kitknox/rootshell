//
//  TerminalPaneState.swift
//  rootshell
//
//  Pane-scoped @Observable state extracted from Ghostty.TerminalView so
//  SwiftUI overlays, TabModel, and TerminalScrollView observe fine-grained
//  property changes directly without ObservableObject / version-counter hacks.
//

import Foundation
import Observation
import CoreGraphics
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
final class TerminalPaneState {

    // MARK: - Restoration State

    /// State for session restoration after app relaunch.
    enum RestorationState: Equatable {
        case none                           // Normal terminal
        case pendingReconnection            // Waiting to reconnect
        case connectingFromRestore          // Actively reconnecting
        case needsPassword(SSHConfig)       // Needs password entry before connect
        case needsAuthentication            // Restored SSH credentials were rejected
        case failed(String)                 // Reconnection failed

        static func == (lhs: RestorationState, rhs: RestorationState) -> Bool {
            switch (lhs, rhs) {
            case (.none, .none):
                return true
            case (.pendingReconnection, .pendingReconnection):
                return true
            case (.connectingFromRestore, .connectingFromRestore):
                return true
            case (.needsPassword(let lhsConfig), .needsPassword(let rhsConfig)):
                return lhsConfig.host == rhsConfig.host && lhsConfig.username == rhsConfig.username
            case (.needsAuthentication, .needsAuthentication):
                return true
            case (.failed(let lhsMsg), .failed(let rhsMsg)):
                return lhsMsg == rhsMsg
            default:
                return false
            }
        }
    }

    // MARK: - Host Callbacks

    @ObservationIgnored var onTitleChanged: (@MainActor () -> Void)?
    @ObservationIgnored var onUserOverrideTitleChanged: (@MainActor () -> Void)?
    @ObservationIgnored var onMouseCaptureChanged: (@MainActor (_ oldValue: Bool, _ newValue: Bool) -> Void)?
    @ObservationIgnored var onProgressReportChanged: (@MainActor () -> Void)? {
        get { progressBox.onAssigned }
        set { progressBox.onAssigned = newValue }
    }
    @ObservationIgnored var onSurfaceOverlayActivityChanged: (@MainActor () -> Void)?

    // MARK: - Title & Working Directory State

    /// The current display title of the surface.
    var title: String = "ghostty" {
        didSet {
            if title != oldValue {
                onTitleChanged?()
            }
        }
    }

    /// Title set by the user via the context menu (overrides session-provided title).
    var userOverrideTitle: String? {
        didSet {
            onUserOverrideTitleChanged?()
        }
    }

    @ObservationIgnored private var titleCache = TerminalBackgroundedCache<String?>(initial: nil)

    /// Title provided by the terminal session (from escape sequences).
    var sessionProvidedTitle: String? {
        get { titleCache.cached }
        set { titleCache.cached = newValue }
    }

    @ObservationIgnored private var commandEchoGate = TerminalCommandEchoGate()

    /// A shell title emitted as an echo of an attach command typed by the app.
    var pendingCommandEcho: (command: String, until: Date)? {
        get { commandEchoGate.pendingCommandEcho }
        set { commandEchoGate.pendingCommandEcho = newValue }
    }

    static var commandEchoTitleWindow: TimeInterval { TerminalCommandEchoGate.commandEchoTitleWindow }
    static var commandEchoMatchPrefix: Int { TerminalCommandEchoGate.commandEchoMatchPrefix }

    /// Consumes a matching, one-shot command echo.
    func consumesCommandEcho(_ title: String) -> Bool {
        commandEchoGate.consumesCommandEcho(title)
    }

    /// Deadline for suppressing titles from a briefly exposed fallback shell.
    var titleSuppressedUntil: Date? {
        get { commandEchoGate.titleSuppressedUntil }
        set { commandEchoGate.titleSuppressedUntil = newValue }
    }

    func suppressesTitleUpdate() -> Bool {
        commandEchoGate.suppressesTitleUpdate()
    }

    // Title change debouncing (like macOS implementation)
    @ObservationIgnored var titleChangeTimer: Timer?
    /// Latest title waiting out the quiet interval, and when it ends.
    @ObservationIgnored var pendingTitleChange: String?
    @ObservationIgnored var titleChangeDeadline: TimeInterval = 0
    /// Leading-and-trailing throttle + bounded scroll deferral for `presentation.title`.
    @ObservationIgnored var presentationTitleThrottle = TerminalTitlePublicationThrottle()
    @ObservationIgnored var presentationTitleTimer: Timer?
    @ObservationIgnored var presentationScrollActivityObserver: NSObjectProtocol?

    /// The current working directory.
    var pwd: String? = nil

    @ObservationIgnored private var workingDirectoryHistory = TerminalWorkingDirectoryHistory()

    /// Most recent working directory the terminal has reported. Cached in a
    /// non-observed property so we can keep it up to date while the resume
    /// gate is up without triggering SwiftUI scene updates.
    var sessionProvidedPwd: String? { workingDirectoryHistory.latest }

    func recordSessionWorkingDirectory(_ directory: String, targetKey: String) {
        workingDirectoryHistory.record(directory, targetKey: targetKey)
    }

    /// Folders the shell has reported on its current host, newest first.
    func recentWorkingDirectories(forTargetKey targetKey: String) -> [String] {
        workingDirectoryHistory.recentDirectories(forTargetKey: targetKey)
    }

    // MARK: - Surface Metrics, Health, Mouse Capture & Scroll State

    /// The cell size of this surface.
    var cellSize: CGSize = .zero

    /// Health state of the surface.
    var healthy: Bool = true

    /// Any error while initializing the surface.
    var error: Error? = nil

    /// Whether mouse capture mode is currently active (tmux, vim mouse mode).
    var isMouseCaptured: Bool = false {
        didSet {
            guard isMouseCaptured != oldValue else { return }
            onMouseCaptureChanged?(oldValue, isMouseCaptured)
        }
    }

    /// Server-rendered panes own scrollback even when the application does
    /// not capture the pointer. Keep scroll routing separate from selection.
    var usesHerdrFallbackScrolling: Bool = false

    /// True while `multiplexerScrollObserver` is feeding multiplexer-derived
    /// values into scrollbarTotal/Offset/Len.
    var multiplexerScrollActive: Bool = false

    // MARK: - Progress & Foreground Program State

    @ObservationIgnored private let progressBox = TerminalDeduplicatedProgressBox<Ghostty.Action.ProgressReport>()

    /// Progress report state (for OSC 9;4 progress indicators).
    /// Identical heartbeats reset the 15s staleness timer and notify
    /// `AgentAttentionCenter` without firing `@Observable` invalidations.
    var progressReport: Ghostty.Action.ProgressReport? {
        get { progressBox.value }
        set { progressBox.value = newValue }
    }

    /// Latest progress report received while backgrounded; published on foreground replay.
    @ObservationIgnored var backgroundProgressReport: Ghostty.Action.ProgressReport?

    /// OSC 7501 program status records for this pane.
    @ObservationIgnored var programStatusRecords = ProgramStatusRecords()

    /// True while the progress indicator shows OSC 7501 progress.
    @ObservationIgnored var programStatusOwnsProgress = false

    /// One identity per source; the highest source wins (`TerminalView+ForegroundProgram`).
    @ObservationIgnored var foregroundProgramSources: [ForegroundProgram.Source: ForegroundProgram] = [:]

    /// OSC 7501 records the shell sends about itself and its command.
    @ObservationIgnored var shellProgramReports = ShellProgramReports()

    /// The replaced session's records, kept until the new session is ready.
    @ObservationIgnored var previousSessionShellReports: ShellProgramReports?

    // MARK: - Connection Health, Remote Ports & Restoration State

    /// Connection health for SSH sessions.
    var connectionHealth: ConnectionHealth?

    @ObservationIgnored private var connectionHealthCache = TerminalBackgroundedCache<ConnectionHealth?>(initial: nil)

    /// Most recent connection-health value observed from the SSH session.
    var sessionProvidedConnectionHealth: ConnectionHealth? {
        get { connectionHealthCache.cached }
        set { connectionHealthCache.cached = newValue }
    }

    /// Listening TCP ports discovered on the host behind this pane.
    var remotePorts: [RemotePort] = []

    /// Images the pane's agent has seen; made when one is first found here.
    @ObservationIgnored var imagePreviews: PaneImagePreviews?

    /// Current restoration state (for restored sessions).
    var restorationState: RestorationState = .none {
        didSet {
            if oldValue != restorationState {
                onSurfaceOverlayActivityChanged?()
            }
        }
    }

    /// Whether the current overlay is from a live disconnection (vs state restoration).
    var isLiveDisconnectionOverlay: Bool = false

    /// A fresh connection that never established a session. Keep this
    /// separate from restoration and live reconnect (neither can edit a host).
    var initialSSHFailure: SSHConnectionFailure? {
        didSet {
            if oldValue != initialSSHFailure { onSurfaceOverlayActivityChanged?() }
        }
    }

    /// Whether this terminal shows a reconnection overlay.
    var showsReconnectionOverlay: Bool {
        if initialSSHFailure != nil { return true }
        switch restorationState {
        case .pendingReconnection, .needsPassword, .needsAuthentication, .failed:
            return true
        case .none, .connectingFromRestore:
            return false
        }
    }

    // MARK: - Overlays State (Search, Compose, Multiplexer Discovery)

    /// Search state for scrollback search.
    var searchState: Ghostty.SearchState? = nil {
        didSet {
            onSurfaceOverlayActivityChanged?()
        }
    }

    var showComposeOverlay: Bool = false {
        didSet {
            if oldValue != showComposeOverlay {
                onSurfaceOverlayActivityChanged?()
            }
        }
    }

    /// The one-time tip about holding the chevron, on screen now.
    var showsKeyboardPinHint = false

    @ObservationIgnored var composeText: String = ""
    #if canImport(UIKit)
    @ObservationIgnored weak var activeComposeTextView: UITextView?
    #endif

    var discoveredSessions: [MultiplexerSession]?
    var discoveredSessionTypes: Set<MultiplexerType> = []
    var sessionDiscoveryIsManual: Bool = false
    var sessionDiscoveryPlaceholder: SessionDiscoveryPlaceholder?
    @ObservationIgnored var discoveredMultiplexerSwipeBindings = MultiplexerSwipeBindings()
    var hasUserTyped: Bool = false
    var sessionSelectionIndex: Int = 0
    var tmuxDiscoveryAttachMode: TmuxAutoMode = TmuxAutoMode.persistedDiscoveryAttachMode
    var herdrDiscoveryAttachMode: HerdrAutoMode = HerdrAutoMode.persistedDiscoveryAttachMode

    // MARK: - Initialization & Lifecycle

    init() {}

    deinit {
        titleChangeTimer?.invalidate()
        presentationTitleTimer?.invalidate()
        if let observer = presentationScrollActivityObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Background Gate & Foreground Replay

    func applySessionTitle(_ newTitle: String, isBackgrounded: Bool) {
        let outcome = titleCache.receive(
            newTitle,
            currentLive: title,
            isBackgrounded: isBackgrounded,
            allowLiveMutation: userOverrideTitle == nil
        )
        if case .updated(let nextTitle) = outcome, let nextTitle {
            title = nextTitle
        }
    }

    @discardableResult
    func applySessionWorkingDirectory(
        _ directory: String,
        targetKey: String,
        isBackgrounded: Bool
    ) -> Bool {
        recordSessionWorkingDirectory(directory, targetKey: targetKey)
        guard !isBackgrounded else { return false }
        if pwd != directory {
            pwd = directory
        }
        return true
    }

    @discardableResult
    func applyConnectionHealth(
        _ health: ConnectionHealth?,
        isBackgrounded: Bool,
        inQuietWindow: Bool
    ) -> Bool {
        switch connectionHealthCache.receive(
            health,
            currentLive: connectionHealth,
            isBackgrounded: isBackgrounded,
            inQuietWindow: inQuietWindow
        ) {
        case .suppressedByQuietWindow:
            return false
        case .updated(let nextHealth):
            connectionHealth = nextHealth
            return true
        case .deferred, .unchanged:
            return true
        }
    }

    func applyProgressReport(_ report: Ghostty.Action.ProgressReport, isBackgrounded: Bool) {
        if isBackgrounded {
            backgroundProgressReport = report
            return
        }
        progressReport = report
    }

    /// Flushes cached session state into the `@Observable` properties on foreground return.
    /// Returns the replayed `pwd` if `pwd` changed, so the host can sync local `connectionConfig`.
    func replayCachedSessionStateOnForeground(skipTitleReplay: Bool = false) -> String? {
        if case .updated(let nextTitle) = titleCache.replay(
            currentLive: title,
            allowReplay: !skipTitleReplay && userOverrideTitle == nil
        ), let nextTitle {
            title = nextTitle
        }
        var replayedPwd: String?
        if let cached = sessionProvidedPwd, cached != pwd {
            pwd = cached
            replayedPwd = cached
        }
        if case .updated(let nextHealth) = connectionHealthCache.replay(currentLive: connectionHealth) {
            connectionHealth = nextHealth
        }
        if let pending = backgroundProgressReport {
            backgroundProgressReport = nil
            progressReport = pending
        }
        return replayedPwd
    }

    /// Cancels timers and clears progress/callbacks during terminal teardown.
    func tearDown() {
        titleChangeTimer?.invalidate()
        titleChangeTimer = nil
        pendingTitleChange = nil
        presentationTitleTimer?.invalidate()
        presentationTitleTimer = nil
        presentationTitleThrottle.reset()
        if let observer = presentationScrollActivityObserver {
            NotificationCenter.default.removeObserver(observer)
            presentationScrollActivityObserver = nil
        }
        progressBox.tearDown()
        onTitleChanged = nil
        onUserOverrideTitleChanged = nil
        onMouseCaptureChanged = nil
        onSurfaceOverlayActivityChanged = nil
    }
}
