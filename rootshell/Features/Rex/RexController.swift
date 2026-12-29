//
//  RexController.swift
//  rootshell
//
//  One connection to a Rex server for one app window. The server owns the
//  sessions, windows and blocks; this projects each attached session as a
//  tab group, each window as a tab and each terminal block as a split pane,
//  and sends what the user does to them back as requests.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Combine
import Foundation
import GhosttyKit
import os
import UIKit

extension Notification.Name {
    /// Posted (object: gateway pane UUID) when a Rex controller ends.
    static let rexControllerDidEnd = Notification.Name("rexControllerDidEnd")
    static let rexSessionDisclosureChanged = Notification.Name("rexSessionDisclosureChanged")
    /// Posted when a Rex controller shows or retires panes, so push routes
    /// that name their blocks resolve again.
    static let rexPaneBindingsChanged = Notification.Name("rexPaneBindingsChanged")
}

@MainActor
@Observable
final class RexController {

    nonisolated static let logger = Logger(subsystem: "com.kk2.rootshell", category: "RexController")

    // MARK: - Registry

    @ObservationIgnored private static var controllers: [UUID: RexController] = [:]

    static func controller(forGateway uuid: UUID) -> RexController? {
        controllers[uuid]
    }

    static func controller(for view: Ghostty.TerminalView) -> RexController? {
        view.rexPaneBinding.flatMap { controllers[$0.gatewayUUID] }
    }

    static func controller(forTab tab: TabModel) -> RexController? {
        tab.rexGatewayUUID.flatMap { controllers[$0] }
    }

    static var all: [RexController] { Array(controllers.values) }

    // MARK: - Identity

    /// The pane this connection hangs off: its status pane, or the SSH
    /// terminal whose connection carries it.
    @ObservationIgnored let gatewayUUID: UUID
    private(set) var endpoint: RexEndpoint
    @ObservationIgnored private weak var weakTabsModel: TabsModel?
    var tabsModel: TabsModel? { weakTabsModel }
    @ObservationIgnored let app: ghostty_app_t
    @ObservationIgnored private(set) weak var ghosttyApp: Ghostty.App?
    @ObservationIgnored private(set) var hostWindowId: String
    @ObservationIgnored var gatewayTabID: UUID?
    /// Closes the status pane's tab. Set by the window that opened it.
    @ObservationIgnored var closeGatewayTab: (() -> Void)?
    /// The sessions a relaunch should show again, for the first connect.
    @ObservationIgnored private var restoreSessionIDs: [String]?
    /// Saved font sizes, by block, until each block's pane is made.
    @ObservationIgnored var restoredFontSizes: [String: Double] = [:]
    /// The window tab a relaunch found selected. It takes the selection
    /// back only from this connection's own gateway tab, so a tab the user
    /// has since moved to is left alone.
    var restoreSelectedWindowID: String? { tabsModel?.pendingRexWindow(for: gatewayUUID) }
    /// The first connect brings back what a relaunch saved, rather than
    /// opening sessions someone asked for: those come back as they were.
    @ObservationIgnored private var isRestoringSavedState = false
    /// The host may start its server for the next connect: the first one,
    /// and one the user asks for. Never a reconnect made on its own.
    @ObservationIgnored private var mayStartServer = true
    /// The user stopped the server: its connection closing is the stop
    /// having worked, not a loss to recover from.
    @ObservationIgnored private var isStoppingServer = false

    /// Connections a relaunch found on terminal panes that have yet to
    /// reconnect, by pane. Each opens when its pane's session is ready.
    @ObservationIgnored private static var pendingRestores: [UUID: SerializableRexConnection] = [:]

    static func setPendingRestore(_ saved: SerializableRexConnection, forGateway uuid: UUID) {
        pendingRestores[uuid] = saved
    }

    static func pendingRestore(forGateway uuid: UUID) -> SerializableRexConnection? {
        pendingRestores[uuid]
    }

    static func takePendingRestore(forGateway uuid: UUID) -> SerializableRexConnection? {
        pendingRestores.removeValue(forKey: uuid)
    }
    /// The terminal pane whose connection carries this one, when one does.
    /// Its shell stays underneath a status card.
    @ObservationIgnored private(set) weak var gatewayTerminal: Ghostty.TerminalView?
    /// The session a profile asked for by label, for the first connect.
    @ObservationIgnored private var wantedSessionLabel: String?

    /// A terminal gateway shows the server's sessions over its shell.
    var showsGatewayCard: Bool { !didEnd && gatewayTerminal != nil }

    /// How the server is reached, naming the connection that carries it.
    var kindLabel: String {
        endpoint.kindLabel(for: serverKind, tssh: gatewayTerminal?.connectionConfig.isTrzsz == true)
    }
    private(set) var serverKind: RexServerKind
    @ObservationIgnored private var instanceID: String?
    private var usingCompatibilitySocket: Bool {
        serverKind == .rootplex && endpoint.serverKind == .rex && endpoint.isSocketRoute
    }
    @ObservationIgnored private var queuedOpens: [OpenRequest] = []
    @ObservationIgnored private var discoveryPath: String?
    @ObservationIgnored private var hostLabel: String?
    var sessionStoreKey: String {
        hostLabel == nil ? endpoint.storeKey : (endpoint.joinAllKey ?? endpoint.storeKey)
    }

    // MARK: - Published state

    enum Phase: Equatable {
        case connecting
        case connected
        /// Lost the connection; retrying with backoff.
        case reconnecting(String)
        /// Retrying cannot help until something changes (the server is too
        /// old, or it turned this client away).
        case failed(String)
    }

    private(set) var phase: Phase = .connecting {
        didSet {
            switch phase {
            case .connected: link.confirm()
            case .connecting, .reconnecting: link.suspect(.reconnecting)
            case .failed: link.fail()
            }
            updateGatewayTabVisibility()
        }
    }
    @ObservationIgnored private(set) lazy var link = MultiplexerLinkMonitor(gatewayUUID: gatewayUUID) { [weak self] in
        self?.serverKind.name ?? RexServerKind.rex.name
    }
    private(set) var serverName: String
    /// Every session on the server, in its order.
    private(set) var sessionList = RexSessionList() {
        didSet {
            let next = sessionList.selection(keeping: gatewaySelection, from: oldValue)
            if next != gatewaySelection { gatewaySelection = next }
        }
    }
    var gatewaySelection: String?
    var gatewayNavigatedByKey = false
    var confirmsStop = false { didSet { notePrompt() } }
    var confirmsDisconnect = false { didSet { notePrompt() } }
    private(set) var promptPageID: UUID?
    private func notePrompt() { promptPageID = page?.pane.uuid ?? gatewayUUID }
    var isPresentingGatewayDialog: Bool {
        renameRequest != nil || closeRequest != nil || choosingSessionHost || confirmsStop || confirmsDisconnect
    }
    var sessions: [RexSessionSummary] { sessionList.sessions }
    private var attachments: [String: Task<Void, Error>] = [:]
    /// Nil for a direct connection. An explicit profile choice leaves the
    /// device's per-server preference alone, including during a quick change.
    private var profileJoinMode: RexSessionJoinMode? {
        didSet { connectionJoinOverride = nil }
    }
    private var connectionJoinOverride: Bool?
    var usesServerJoinPreference: Bool { (profileJoinMode ?? .server) == .server }

    var alwaysJoinAllSessions: Bool {
        get {
            access(keyPath: \.alwaysJoinAllSessions)
            return connectionJoinOverride ?? (profileJoinMode ?? .server).joinsAll(
                serverPreference: endpoint.joinAllKey.map(RexSessionStore.joinsAll(for:)) ?? false)
        }
        set {
            if usesServerJoinPreference {
                guard let key = endpoint.joinAllKey else { return }
                withMutation(keyPath: \.alwaysJoinAllSessions) {
                    RexSessionStore.setJoinsAll(newValue, for: key)
                }
            } else {
                connectionJoinOverride = newValue
            }
            if newValue { joinAllSessions() }
        }
    }

    var choosingSessionHost = false { didSet { notePrompt() } }
    /// Sessions shown as tab groups here.
    private(set) var attachedSessionIDs: [String] = [] {
        didSet {
            if oldValue != attachedSessionIDs { pendingSessionOrder = nil }
        }
    }
    /// Sidebar-only preview until the server publishes its order.
    private(set) var pendingSessionOrder: (id: UUID, sessions: [String])?
    /// How many windows each attached session has, for the session list.
    var windowCounts: [String: Int] = [:]
    /// The version of Rex the server runs, once it has said.
    private(set) var serverVersion: String?
    private(set) var serverStatus: RexServerStatus?
    private(set) var creators: RexCreatorList?
    @ObservationIgnored private var statusSequence = 0
    /// A session the status screen should offer to rename, or to close.
    var renameRequest: String? { didSet { notePrompt() } }
    var closeRequest: String? { didSet { notePrompt() } }

    func cancelPrompts() {
        renameRequest = nil
        closeRequest = nil
        choosingSessionHost = false
        confirmsStop = false
        confirmsDisconnect = false
    }
    var lastActionError: String?
    private(set) var didEnd = false
    /// The configuration file's actions, for running from a menu.
    var serverActions: [RexActionInfo] = []

    var isActive: Bool { phase == .connected && !didEnd }

    /// Typed input is kept for delivery: now, or after a reconnect.
    var acceptsInput: Bool {
        if didEnd { return false }
        if case .failed = phase { return false }
        return true
    }

    // MARK: - Connection state

    @ObservationIgnored private(set) var transport: (any RexTransport)?
    @ObservationIgnored private(set) var channel: RexControlChannel?
    @ObservationIgnored private(set) var clientID: String?
    @ObservationIgnored private var reconnectToken: String?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectAttempt = 0
    /// The attempt under way, if any; a second resume signal must not
    /// restart it. One that failed moved `generation` on and no longer counts.
    @ObservationIgnored private var connectingGeneration: UUID?
    @ObservationIgnored private var attemptStartedAt = ContinuousClock.now
    @ObservationIgnored private var attemptLimit: Task<Void, Never>?
    /// The server was not at its last socket path: ask the host again.
    @ObservationIgnored private var needsLookup = false
    @ObservationIgnored private var dialsKnownPath = false
    var isConnecting: Bool { connectingGeneration != nil && connectingGeneration == generation }
    /// Distinguishes a late callback from an earlier connection.
    @ObservationIgnored private(set) var generation = UUID()
    /// When the current control connection opened; restarts on reconnect.
    @ObservationIgnored private(set) var controlOpenedAt: Date?

    // The connection under a terminal gateway.

    private enum GatewayState { case up, down, gaveUp }
    /// While it is down its pane dials, and there is nothing to dial over.
    @ObservationIgnored private var gatewayState = GatewayState.up
    @ObservationIgnored private var gatewayAttemptAt = ContinuousClock.now
    /// The pane's session the current connection or attempt runs over.
    @ObservationIgnored private weak var servedSession: AnyObject?
    /// The server answered over the pane's current session.
    @ObservationIgnored private(set) var gatewayWasWorking = false
    @ObservationIgnored private var gatewayWatch: RexGatewayWatch?
    /// The plain SSH session that carries this, if one does.
    var carrier: CitadelSSHSession? { gatewayTerminal?.session as? CitadelSSHSession }
    /// Since when the server owes an answer: to an attempt to connect, or on
    /// the open connection.
    var waitingSince: ContinuousClock.Instant? { isConnecting ? attemptStartedAt : channel?.waitingSince }

    /// Tells a Connection Info request from a later controller on the same pane.
    @ObservationIgnored let connectionInfoID = UUID()

    // MARK: - Projection

    @ObservationIgnored var views: [String: RexSessionView] = [:]
    @ObservationIgnored var viewFetches: Set<String> = []
    @ObservationIgnored var viewRefetchWanted: Set<String> = []
    /// A window must finish moving before its session's next view is applied.
    @ObservationIgnored let windowPlacements = RexWindowPlacements()
    @ObservationIgnored var tabs: [String: TabModel] = [:]
    @ObservationIgnored var paneViews: [String: Ghostty.TerminalView] = [:]
    @ObservationIgnored var paneSessions: [String: RexPaneSession] = [:]
    @ObservationIgnored var blockStreams: [String: RexBlockStream] = [:]
    /// One-time tickets from the bootstrap, by block.
    @ObservationIgnored var tickets: [String: (ticket: String, expires: Date)] = [:]
    @ObservationIgnored var blockOwners: [String: String] = [:]
    /// Where the server last found each block's foreground program.
    @ObservationIgnored var blockDirectories: [String: String] = [:]
    /// Blocks whose program status is being read, with the status events
    /// that arrived meanwhile; those past the read's seq apply after it.
    @ObservationIgnored var programStatusReads: [String: (read: UUID, events: [(seq: Int, event: RexBlockEvent)])] = [:]
    /// The process that made each block's records, by record id.
    @ObservationIgnored var programStatusOwners: [String: [String: Int]] = [:]
    /// Windows this client just created, by id, to show once their tabs exist.
    @ObservationIgnored var pendingWindows: [String: PendingWindow] = [:]
    struct PendingWindow {
        /// The app window that asked for it, where its tab opens.
        let windowId: String?
    }
    /// The app window a session was opened from, until its first view.
    @ObservationIgnored var sessionWindowIds: [String: String] = [:]
    /// A pane a local pane request should leave the keyboard in.
    @ObservationIgnored var requestedFocus: RequestedFocus?
    /// Tells the server's focus from echoes of this client's own moves.
    @ObservationIgnored var focusGate = RexFocusGate()
    /// Servers an action this client is running may call, by the id the
    /// action was given for each. Each id lives only as long as its action.
    @ObservationIgnored var relayGrants: [String: UUID] = [:]
    /// The last request another client made of this one; the next waits for it.
    @ObservationIgnored var performing: Task<Void, Never>?
    @ObservationIgnored let input = RexInputQueue()
    /// The configuration file's key bindings.
    @ObservationIgnored var keymap = RexKeymap()
    /// The server's own actions a key can be bound to.
    @ObservationIgnored var bindableServerActions: Set<String> = []
    /// The pane a key sequence was started in.
    @ObservationIgnored var keySequencePane: String?
    /// Keys a binding took going down: their releases go nowhere either.
    @ObservationIgnored var boundKeysDown: Set<String> = []
    /// Questions the server's actions put to the user.
    @ObservationIgnored let prompts = RexPromptPresenter()

    // MARK: - Lifecycle

    private init(
        gatewayUUID: UUID,
        endpoint: RexEndpoint,
        tabsModel: TabsModel,
        app: ghostty_app_t,
        ghosttyApp: Ghostty.App,
        hostWindowId: String
    ) {
        self.gatewayUUID = gatewayUUID
        self.endpoint = endpoint
        self.weakTabsModel = tabsModel
        self.app = app
        self.ghosttyApp = ghosttyApp
        self.hostWindowId = hostWindowId
        self.serverName = endpoint.displayName
        self.serverKind = endpoint.serverKind
        prompts.window = { [weak self] in self?.presentationWindow }
        input.onReceived = { [weak self] blockID, sentAt, rtt in
            guard let self, let view = self.paneViews[blockID], view.awaitsTypingPredictionReceipt,
                  let stream = self.blockStreams[blockID] else { return }
            view.noteTypingPredictionReceived(sentBefore: sentAt, rtt: rtt)
            stream.inputReceived(sentAt)
        }
        input.onWriteFailure = { [weak self] error in
            self?.lastActionError = String(
                localized: "Some input did not reach the server: \(Self.describe(error))",
                comment: "Rex: a paste or other typed bytes failed to send")
        }
    }

    /// Creates the controller for a gateway pane and connects. Idempotent.
    @discardableResult
    static func start(
        gatewayUUID: UUID,
        endpoint: RexEndpoint,
        tabsModel: TabsModel,
        app: ghostty_app_t,
        ghosttyApp: Ghostty.App,
        hostWindowId: String,
        restoring saved: SerializableRexConnection? = nil
    ) -> RexController {
        if let existing = controllers[gatewayUUID] { return existing }
        let controller = RexController(
            gatewayUUID: gatewayUUID,
            endpoint: endpoint,
            tabsModel: tabsModel,
            app: app,
            ghosttyApp: ghosttyApp,
            hostWindowId: hostWindowId
        )
        controllers[gatewayUUID] = controller
        controller.profileJoinMode = saved?.sessionJoinMode
        controller.hostLabel = saved?.hostLabel
        controller.restoreSessionIDs = saved?.sessionIDs
        controller.restoredFontSizes = saved?.fontSizes ?? [:]
        controller.isRestoringSavedState = saved?.sessionIDs != nil
        controller.installLifecycleObservers()
        controller.connect()
        return controller
    }

    func gatewayDidMove(toWindow windowId: String, model: TabsModel) {
        hostWindowId = windowId
        weakTabsModel = model
        dropCopies { $0.hostModel === model }
    }

    /// Live connections can match across sockets. After a disconnect the
    /// daemon may have restarted, so only the original route is reliable.
    static func reusableController(
        for target: RexEndpoint, on current: RexController? = nil,
        instanceID: String? = nil, hostLabel: String? = nil
    ) -> RexController? {
        func matches(_ controller: RexController) -> Bool {
            let live = controller.isActive && controller.channel != nil
            return controller.endpoint.matches(
                target, savedHost: controller.hostLabel != nil, targetSavedHost: hostLabel != nil,
                liveInstanceID: live ? controller.instanceID : nil, targetInstanceID: instanceID
            )
        }
        if let current, matches(current) { return current }
        return all.first { matches($0) }
    }

    /// Opens the Rex server on the host `gateway` is connected to, over that
    /// pane's own connection. `sessionLabel` names the session to show,
    /// created if the server has none by that name; `sessionID` is one the
    /// user picked from the host's list. Idempotent.
    @discardableResult
    static func start(
        on gateway: Ghostty.TerminalView,
        tabsModel: TabsModel,
        sessionLabel: String?,
        sessionID: String? = nil,
        joinMode: RexSessionJoinMode? = nil,
        kind: RexServerKind = .rex,
        socketPath: String? = nil,
        instanceID: String? = nil,
        hostLabel: String? = nil,
        restoring saved: SerializableRexConnection? = nil
    ) -> RexController? {
        let endpoint = RexEndpoint.target(ssh: gateway.connectionConfig.underlyingSSHConfig, kind: kind, socketPath: socketPath)
        let current = controllers[gateway.uuid]
        let savedHost = saved?.hostLabel ?? hostLabel
        guard savedHost == nil || endpoint.hasFixedSocket else { return nil }
        if let open = reusableController(for: endpoint, on: current, instanceID: instanceID, hostLabel: savedHost) {
            if let saved {
                open.adoptRestoreSelection(in: tabsModel, from: gateway.uuid,
                                           window: saved.selectedWindowID, status: false)
            }
            open.openRequestedSessions(sessionID: sessionID, label: sessionLabel, joinMode: joinMode, restoring: saved)
            return open
        }
        // A gateway can carry only one controller. Never give a session ID
        // from one daemon to the other, even when their IDs happen to match.
        if let current {
            if kind == current.serverKind {
                current.lastActionError = String(localized: "Open another terminal connection to use a different \(kind.name) server.")
            } else {
                current.lastActionError = String(localized: "Open another terminal connection to use \(kind.name) alongside \(current.serverKind.name).")
            }
            current.showStatusTab()
            return nil
        }
        guard let ghosttyApp = gateway.ghosttyApp, let app = ghosttyApp.app else { return nil }
        gateway.rexAutoAttachSuppressed = false
        let controller = RexController(
            gatewayUUID: gateway.uuid,
            endpoint: endpoint,
            tabsModel: tabsModel,
            app: app,
            ghosttyApp: ghosttyApp,
            hostWindowId: gateway.windowId
        )
        controller.profileJoinMode = saved?.sessionJoinMode ?? joinMode
        controller.hostLabel = savedHost
        controller.gatewayTerminal = gateway
        controller.gatewayTabID = gateway.containingTabID
        if let saved {
            // What a relaunch found showing comes back as it was.
            controller.restoreSessionIDs = saved.sessionIDs
            controller.restoredFontSizes = saved.fontSizes ?? [:]
            controller.isRestoringSavedState = saved.sessionIDs != nil
            if saved.sessionIDs == nil { controller.wantedSessionLabel = sessionLabel }
        } else if let sessionID {
            // Discovery already located a running server. Open that exact
            // socket without starting a replacement if it has since stopped.
            controller.discoveryPath = socketPath
            controller.mayStartServer = false
            controller.restoreSessionIDs = [sessionID]
        } else {
            controller.wantedSessionLabel = sessionLabel
        }
        controllers[gateway.uuid] = controller
        // Groups the carrying shell with the server's tabs, not by its host.
        // After registering, so the group's title finds the server's name.
        if let tabID = gateway.containingTabID, let tab = tabsModel.tab(withID: tabID) {
            tab.rexGatewayGroupSessionID = nil
            tab.rexGatewayUUID = gateway.uuid
            tabsModel.markGroupingInputsChanged(for: tabID)
        }
        controller.installLifecycleObservers()
        controller.connect()
        gateway.updateRexGatewayOverlay()
        return controller
    }

    /// Ends the connection and removes every tab it projected. The sessions
    /// keep running on the server.
    func stop() {
        guard !didEnd else { return }
        didEnd = true
        updateGatewayTabVisibility()
        link.confirm()
        gatewayWatch?.stop()
        gatewayWatch = nil
        attemptLimit?.cancel()
        tabsModel?.finishProjectionRestore(owner: gatewayUUID)
        generation = UUID()
        resetSessionRequests()
        connectTask?.cancel()
        reconnectTask?.cancel()
        eventTask?.cancel()
        input.reset()
        prompts.endAll()
        relayGrants.removeAll()
        for stream in blockStreams.values { stream.stop(end: false) }
        blockStreams.removeAll()
        channel?.close()
        channel = nil
        let transport = self.transport
        self.transport = nil
        Task { await transport?.shutdown() }
        dropCopies()
        pruneAll()
        TabPlacement.projectionDidEnd(self)
        for observer in lifecycleObservers { NotificationCenter.default.removeObserver(observer) }
        lifecycleObservers.removeAll()
        connectivityCancellable = nil
        Self.controllers.removeValue(forKey: gatewayUUID)
        // The carrying shell outlives the connection: it regroups by host,
        // or with another Rex connection a split of it still carries.
        if let tabsModel, let tabID = gatewayTabID, let gateway = tabsModel.tab(withID: tabID),
           !gateway.isRexGateway, gateway.rexGatewayUUID == gatewayUUID {
            let remaining = Self.controllers.values.first { $0.gatewayTabID == tabID }
            gateway.rexGatewayUUID = remaining?.gatewayUUID
            gateway.rexGatewayGroupSessionID = nil
            remaining?.refreshGatewayGroup()
            tabsModel.markGroupingInputsChanged(for: tabID)
        }
        gatewayTerminal?.updateRexGatewayOverlay()
        NotificationCenter.default.post(name: .rexControllerDidEnd, object: gatewayUUID)
    }

    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var connectivityCancellable: AnyCancellable?

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        connectivityCancellable = NetworkReachabilityMonitor.shared.connectivityRestored
            .merge(with: NetworkReachabilityMonitor.shared.networkPathUpdated)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.networkPathDidChange() }
        if gatewayTerminal != nil { gatewayWatch = RexGatewayWatch(controller: self) }
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.foregroundDidResume() }
        })
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.awaitsResume = true }
        })
        lifecycleObservers.append(center.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateGatewayTabVisibility() }
        })
    }

    /// The app went to the background since the last resume. The next one
    /// replaces an attempt in flight: its handshake may have stalled across
    /// the suspension, and no timeout ends it.
    @ObservationIgnored private var awaitsResume = false

    /// The app's foreground gate opened. On iOS it opens after
    /// `didBecomeActive`, and a reconnect or stream skipped while it was
    /// shut has nothing else to start it again.
    static func foregroundGateDidOpen() {
        for controller in all { controller.foregroundDidResume() }
    }

    private func foregroundDidResume() {
        guard !didEnd, !Ghostty.isAppBackgroundedAtomic else { return }
        let resuming = awaitsResume
        awaitsResume = false
        guard gatewayState == .up else {
            // The pane's own reconnect resumes with the app.
            if resuming, gatewayState == .down { link.suspect(.reconnecting, resuming: true) }
            return
        }
        if resuming { gatewayWatch?.check(.returned) }
        switch phase {
        case .reconnecting:
            // Coming back to the app is not the user asking for a server.
            // A second signal for the same resume leaves its attempt alone.
            if resuming {
                reconnectAttempt = 0
                link.suspect(.reconnecting, resuming: true)
            }
            if resuming || !isConnecting { reconnectNow() }
        case .connecting:
            // The first attempt can stall the same way, and offers no retry.
            if resuming { reconnectNow() }
        case .connected:
            attachPendingPanes()
            if resuming { verifyConnection() }
        case .failed:
            break
        }
    }

    /// The network is back or is another one. A backoff has nothing left to
    /// wait for, and what looks connected may not be any more.
    private func networkPathDidChange() {
        guard !didEnd, !Ghostty.isAppBackgroundedAtomic else { return }
        guard gatewayState == .up else {
            hurryGateway()
            return
        }
        gatewayWatch?.check(.pathChanged)
        switch phase {
        case .reconnecting where !isConnecting || gatewayTerminal == nil:
            reconnectAttempt = 0
            reconnectNow()
        case .connected where gatewayTerminal == nil && !endpoint.isLocal:
            verifyConnection(timeout: .seconds(10))
        default:
            break
        }
    }

    private func hurryGateway() {
        guard let gatewayTerminal, let manager = gatewayTerminal.reconnectionManager else { return }
        switch manager.state {
        case .manualReconnectRequired where manager.config.enabled:
            manager.manualReconnect(immediate: true)
        case .waitingToReconnect:
            manager.triggerImmediateRetry()
        case .reconnecting:
            // One that hears nothing is likely stuck on the old route. Path
            // changes come in bursts, so a young one gets its chance.
            let heard = max(gatewayAttemptAt, carrier?.lastReceived ?? gatewayAttemptAt)
            guard let carrier, !carrier.mayAwaitUser, heard.duration(to: .now) > .seconds(3) else { return }
            gatewayAttemptAt = .now
            manager.triggerImmediateRetry(abortInFlight: true)
        default:
            break
        }
    }

    /// The terminal pane's connection changed state. Its pane dials again;
    /// what rode on it follows once there is a new one.
    func gatewayReconnectionChanged(_ state: ReconnectionManager.State) {
        guard !didEnd, gatewayTerminal != nil else { return }
        switch state {
        case .disconnected, .waitingToReconnect, .reconnecting:
            if case .reconnecting = state { gatewayAttemptAt = .now }
            guard gatewayState != .down, !endIfStoppingServer() else { return }
            gatewayState = .down
            leaveGateway()
            phase = .reconnecting(ReconnectionManager.DisconnectReason.networkLost.description)
            tabsModel?.revealRestoringGateway(owner: gatewayUUID)
        case .connected:
            gatewayDidReconnect()
        case .manualReconnectRequired, .failed, .idle:
            guard gatewayState == .down else { return }
            gatewayState = .gaveUp
            var reason = String(localized: "The SSH connection could not be restored.")
            if case .failed(let message) = state { reason = message }
            fail(reason)
        }
    }

    private func leaveGateway() {
        generation = UUID()
        connectTask?.cancel()
        reconnectTask?.cancel()
        dropConnection()
        stopStreams()
    }

    /// The terminal pane's connection is lost and, with auto-reconnect off,
    /// only the user has it dialed again.
    func gatewayWentSilent() {
        guard !didEnd, gatewayState == .up, !endIfStoppingServer() else { return }
        gatewayState = .gaveUp
        leaveGateway()
        fail(String(localized: "The server no longer answers over SSH."))
    }

    /// It was only slow after all.
    func gatewayAnswered() {
        guard !didEnd, gatewayState == .gaveUp else { return }
        gatewayState = .up
        phase = .connecting
        reconnectNow()
    }

    /// The terminal pane has a session that can carry this. Told once when
    /// it is logged in and again when its shell is ready.
    func gatewayDidReconnect() {
        guard !didEnd, let session = gatewayTerminal?.session else { return }
        gatewayState = .up
        if servedSession === (session as AnyObject) {
            guard case .reconnecting = phase, !isConnecting else { return }
        } else {
            gatewayWasWorking = false
        }
        reconnectAttempt = 0
        reconnectNow()
    }

    private func verifyConnection(timeout: Duration = .seconds(5)) {
        guard isActive, let channel else { return }
        channel.probe()
        link.verify(isCurrent: { [weak self] in self?.isActive == true && self?.channel === channel }) { [weak self] in
            do {
                _ = try await channel.request(
                    "server.status", RexEmptyPayload(), as: RexServerStatus.self, timeout: timeout)
                return .answered
            } catch RexError.timedOut {
                // Over a pane's own connection a new stream would wait on
                // the same link; tssh delivers this one once it is back.
                if self?.gatewayTerminal != nil { return .waiting }
                channel.abort()
                return .lost
            } catch RexError.closed {
                return .lost
            } catch {
                return .answered
            }
        }
    }

    // MARK: - Connecting

    private func connect() {
        guard !didEnd else { return }
        connectTask?.cancel()
        let generation = UUID()
        self.generation = generation
        // Nothing of an earlier attempt keeps running beside this one.
        dropConnection()
        connectingGeneration = generation
        attemptStartedAt = .now
        servedSession = gatewayTerminal?.session as AnyObject?
        connectTask = Task { [weak self] in
            await self?.performConnect(generation: generation)
        }
        limitAttempt(generation: generation)
    }

    /// An attempt over a pane's connection has steps that never end by
    /// themselves once that connection is dead or the server is stuck.
    private func limitAttempt(generation: UUID) {
        attemptLimit?.cancel()
        guard gatewayTerminal != nil else { return }
        var remaining = mayStartServer ? 30.0 : min(max(15, 20 * (carrier?.roundTrip ?? 0)), 30)
        // Seconds in which the connection itself brings something do not
        // count: many sessions take a slow link a while.
        attemptLimit = Task { [weak self] in
            while remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.generation == generation, self.isConnecting else { return }
                // tssh delivers what is in flight once it has contact again.
                let trzsz = TmuxController.gatewayTrzszSession(for: self.gatewayTerminal?.session)
                let isReceiving = (self.channel?.lastHeard).map { $0.duration(to: .now) < .seconds(2) } ?? false
                if trzsz?.state.isConnected != false, !isReceiving { remaining -= 1 }
            }
            guard let self else { return }
            // Something listens at that path without answering. A connection
            // that brought nothing says nothing about the path.
            if self.dialsKnownPath, self.carrier == nil || (self.carrier?.lastReceived).map({ $0 > self.attemptStartedAt }) == true {
                self.needsLookup = true
            }
            self.attemptFailed(RexError.timedOut(method: "the connection"))
        }
    }

    private func resetSessionRequests() {
        pendingSessionOrder = nil
        for task in attachments.values { task.cancel() }
        attachments.removeAll()
        windowPlacements.reset()
        viewFetches.removeAll()
        viewRefetchWanted.removeAll()
        pendingWindows.removeAll()
        sessionWindowIds.removeAll()
    }

    /// Closes the control connection and what carries it, leaving the
    /// controller to connect again. Call once `generation` has moved on or
    /// the connection has ended, so the close is not mistaken for a lost link.
    private func dropConnection() {
        resetSessionRequests()
        let channel = self.channel
        let transport = self.transport
        guard channel != nil || transport != nil else { return }
        self.channel = nil
        self.transport = nil
        eventTask?.cancel()
        input.channelClosed()
        focusGate.connectionClosed()
        keymap.cancel()
        prompts.endAll()
        relayGrants.removeAll()
        channel?.close()
        Task { await transport?.shutdown() }
    }

    /// The user asked for another try: the host may start its server for it.
    func retryNow() {
        guard !didEnd else { return }
        discoveryPath = nil
        mayStartServer = true
        if gatewayState == .up {
            if case .failed = phase { phase = .connecting }
            reconnectNow()
        } else {
            gatewayTerminal?.manualReconnect()
        }
    }

    private func reconnectNow() {
        guard !didEnd else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        connect()
    }

    private var helloClient: RexClientInfo {
        #if targetEnvironment(macCatalyst)
        let platform = "macos"
        #elseif os(visionOS)
        let platform = "other"
        #else
        let platform = "ios"
        #endif
        return RexClientInfo(
            platform: platform,
            name: "rootshell",
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            label: UIDevice.current.name
        )
    }

    private func performConnect(generation: UUID) async {
        defer { if connectingGeneration == generation { connectingGeneration = nil } }
        let wasConnected = clientID != nil
        dialsKnownPath = false
        do {
            let transport: any RexTransport
            if case .gateway(let host, let key, let kind, let socket) = endpoint {
                // The pane is gone: so is the connection that carried this.
                guard let gatewayTerminal else {
                    stop()
                    return
                }
                // A saved host must never fall back to the CLI's default
                // daemon on retry, reconnect or window restoration.
                let path: String
                if let pinned = hostLabel == nil ? discoveryPath : socket {
                    path = pinned
                } else if let socket, wasConnected, !mayStartServer, !needsLookup {
                    // It rarely moves, and asking costs a login shell.
                    path = socket
                    dialsKnownPath = true
                } else {
                    path = try await RexGatewayTransport.resolvePath(
                        for: gatewayTerminal, autostart: mayStartServer, kind: kind ?? .rex)
                    guard self.generation == generation, !didEnd else { return }
                    endpoint = .gateway(host: host, key: key, kind: kind, socketPath: path)
                }
                transport = try RexGatewayTransport.make(for: gatewayTerminal, path: path)
            } else {
                transport = try await endpoint.makeTransport(gatewayUUID: gatewayUUID)
            }
            guard self.generation == generation, !didEnd else {
                await transport.shutdown()
                return
            }
            let hello = RexHello(
                apiRevision: Rex.apiRevision,
                apiMinRevision: Rex.minimumRevision,
                client: helloClient,
                reconnectToken: reconnectToken
            )
            let channel: RexControlChannel
            do {
                let socket = try await transport.openSocket(path: "/api/control", subprotocol: Rex.controlSubprotocol)
                channel = try await RexControlChannel.open(
                    socket: socket, hello: hello, timeout: transport.openTimeout,
                    pingInterval: transport.pingInterval, silenceLimit: transport.silenceLimit
                ) { [weak self] error in
                    Task { @MainActor [weak self] in self?.channelDidClose(error, generation: generation) }
                }
            } catch {
                await transport.shutdown()
                throw error
            }
            guard self.generation == generation, !didEnd else {
                channel.close()
                await transport.shutdown()
                return
            }
            self.transport = transport
            self.channel = channel
            controlOpenedAt = Date()
            reconnectToken = channel.welcome.client?.reconnectToken

            var request = RexBootstrapRequest()
            if wasConnected {
                // What was showing comes back, and nothing when nothing was.
                request.attachSessionIds = attachedSessionIDs
            } else if let restoreSessionIDs {
                request.attachSessionIds = restoreSessionIDs
            } else if wantedSessionLabel != nil {
                // Found by its label once the server has listed its sessions.
                request.attachSessionIds = []
            } else {
                request.preferredSessionId = RexSessionStore.sessionID(for: sessionStoreKey)
            }
            let boot = try await channel.request("session.bootstrap", request, as: RexBootstrapResult.self)
            guard self.generation == generation, !didEnd else { return }
            let status = boot.value.serverStatus
            discoveryPath = nil
            needsLookup = false
            gatewayWasWorking = true
            if instanceID != status.instanceId {
                serverKind = endpoint.serverKind
                serverName = endpoint.displayName
            }
            if status.isRootplex { recognizeRootplex() }
            if !status.instanceId.isEmpty,
               let other = Self.all.first(where: { candidate in
                   guard candidate !== self, candidate.instanceID == status.instanceId else { return false }
                   // A disconnected saved route may have queued requests.
                   // Never transfer them to a default route using a stale ID.
                   if candidate.hostLabel != nil && !(candidate.isActive && candidate.channel != nil) {
                       return hostLabel != nil && endpoint == candidate.endpoint
                   }
                   return true
               }) {
                // One controller per live daemon. Preserve an explicit route
                // before preferring the native socket over a compatibility alias.
                let keepOther = other.hostLabel != nil
                    || (hostLabel == nil && (!other.usingCompatibilitySocket || usingCompatibilitySocket || !endpoint.isSocketRoute))
                if other.isActive, other.channel != nil, keepOther {
                    other.absorb(self)
                    return
                }
                absorb(other)
            }
            instanceID = status.instanceId
            let restoring = isRestoringSavedState
            isRestoringSavedState = false
            restoreSessionIDs = nil
            mayStartServer = false
            apply(boot.value, baseline: boot.seq, channel: channel, selectActive: !wasConnected && !restoring)
            declareClientActions(on: channel)
            // A second route to this server can still have sessions queued
            // for attachment. Its selection survives the first bootstrap.
            if let target = restoreSelectedWindowID, !queuedOpens.contains(where: {
                if case .restore(_, let window) = $0 { return window == target }
                return false
            }) {
                tabsModel?.finishProjectionRestore(owner: gatewayUUID)
            }
            reconnectAttempt = 0
            phase = .connected
            attachPendingPanes()
            reportHeldFocus()
            // Input held while disconnected follows the panes' claims.
            input.attach(channel)
            fetchServerVersion()
            creators = nil
            if channel.revision >= 47 { refreshCreators(on: channel) }
            // A session opened on purpose opens on a shell. One a relaunch
            // or a reconnect brings back stays as it was left.
            if !wasConnected, !restoring {
                for sessionID in attachedSessionIDs where views[sessionID]?.windows.isEmpty == true {
                    requestNewWindow(inSession: sessionID)
                }
            }
            if let label = wantedSessionLabel {
                wantedSessionLabel = nil
                handle(.label(label))
            }
            let requests = queuedOpens
            queuedOpens.removeAll()
            for request in requests { handle(request) }
            if alwaysJoinAllSessions { joinAllSessions() }
        } catch {
            guard self.generation == generation, !didEnd else { return }
            if dialsKnownPath { needsLookup = true }
            attemptFailed(error)
        }
    }

    private func apply(_ boot: RexBootstrapResult, baseline: Int, channel: RexControlChannel, selectActive: Bool) {
        serverStatus = boot.serverStatus
        statusSequence = baseline
        clientID = boot.clientId
        sessionList = RexSessionList(sessions: boot.sessions, sequence: baseline)
        let expires = Date()
        tickets.removeAll()
        for ticket in boot.dataTickets ?? [] where ticket.dataRefId == Rex.terminalDataRef {
            tickets[ticket.blockId] = (ticket.ticket, expires.addingTimeInterval(Double(ticket.expiresInMs) / 1000 - 5))
        }
        let attached = boot.attached
        attachedSessionIDs = sessionList.ordered(attached.map(\.view.sessionId))
        // A session that went away while disconnected takes its tabs with it.
        for sessionID in views.keys where !attachedSessionIDs.contains(sessionID) {
            removeSession(sessionID)
        }
        // A reconnect starts every stream over: the old ones ended with it.
        for stream in blockStreams.values { stream.stop(end: false) }
        blockStreams.removeAll()
        for session in paneSessions.values {
            session.isStreamLive = false
            session.resizes = RexResizeQueue()
            session.lastSentTheme = nil
            session.lastSentFocus = nil
        }
        for item in attached {
            views[item.view.sessionId] = nil
            apply(item.view, selectActive: selectActive)
        }
        startEvents(on: channel, after: baseline)
    }

    private func startEvents(on channel: RexControlChannel, after baseline: Int) {
        eventTask?.cancel()
        let generation = self.generation
        eventTask = Task { [weak self] in
            for await (seq, event) in channel.events {
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                // Events up to the bootstrap's seq are already in its result.
                if seq > baseline { self.handle(event, seq: seq) }
            }
        }
    }

    // MARK: - Losing the connection

    private func channelDidClose(_ error: Error, generation: UUID) {
        guard self.generation == generation, !didEnd else { return }
        Self.logger.info("rex control channel closed: \(String(describing: error), privacy: .public)")
        if endIfStoppingServer() { return }
        dropConnection()
        stopStreams()
        scheduleReconnect(reason: Self.describe(error))
    }

    /// However the connection is lost while the server is being stopped, it
    /// ends there: another one could start the server again.
    private func endIfStoppingServer() -> Bool {
        guard isStoppingServer else { return false }
        disconnect()
        return true
    }

    private func stopStreams() {
        for stream in blockStreams.values { stream.stop(end: false) }
        blockStreams.removeAll()
        for session in paneSessions.values {
            session.isStreamLive = false
        }
        refreshPanePredictions()
    }

    /// No retry is coming: held input would land much later.
    private func fail(_ message: String) {
        input.reset()
        focusGate.discardHeld()
        phase = .failed(message)
        tabsModel?.finishProjectionRestore(owner: gatewayUUID)
    }

    private func attemptFailed(_ error: Error) {
        // The control connection can be healthy when only the bootstrap
        // failed: it and its transport end with the attempt.
        generation = UUID()
        connectTask?.cancel()
        dropConnection()
        let message = Self.describe(error)
        Self.logger.error("rex connect failed: \(message, privacy: .public)")
        if isFinal(error) {
            fail(message)
            return
        }
        scheduleReconnect(reason: message)
    }

    /// Retrying cannot help until something changes.
    private func isFinal(_ error: Error) -> Bool {
        // A server that was just there may be restarting.
        if error is RexGatewayTransport.NotRunning { return clientID == nil || reconnectAttempt >= 5 }
        if case RexError.incompatible = error { return true }
        if case RexError.refused(let status, _) = error, status == 403 { return true }
        if case RexPairingError.notPaired = error { return true }
        return false
    }

    private func scheduleReconnect(reason: String) {
        guard !didEnd else { return }
        phase = .reconnecting(reason)
        tabsModel?.revealRestoringGateway(owner: gatewayUUID)
        guard gatewayState == .up else { return }
        reconnectAttempt += 1
        let delay = min(30.0, pow(2.0, Double(min(reconnectAttempt, 5)) - 1))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, !self.didEnd else { return }
            // A suspended app cannot hold a socket; try again once it is back.
            guard !Ghostty.isAppBackgroundedAtomic else { return }
            self.connect()
        }
    }

    private static func describe(_ error: Error) -> String {
        if let described = (error as? LocalizedError)?.errorDescription { return described }
        // An NSError's description is its message; printing the error
        // itself would show its domain, code and user info as well.
        return (error as NSError).localizedDescription
    }

    // MARK: - Events

    private func handle(_ event: RexEvent, seq: Int) {
        switch event {
        case .sessionCreated(let session):
            guard seq > sessionList.sequence, !sessions.contains(where: { $0.sessionId == session.sessionId }) else { return }
            sessionList.replace(sessions + [session], at: seq)
            if attachedSessionIDs.contains(session.sessionId) {
                attachedSessionIDs = sessionList.ordered(attachedSessionIDs)
            } else if alwaysJoinAllSessions {
                attachSession(session.sessionId, restoring: true)
            }
        case .sessionDestroyed(let sessionID):
            guard seq > sessionList.sequence else { return }
            sessionList.replace(sessions.filter { $0.sessionId != sessionID }, at: seq)
            sessionDisappeared(sessionID)
        case .sessionMoved(let id, let before):
            if sessionList.moved(id, before: before, at: seq) {
                attachedSessionIDs = sessionList.ordered(attachedSessionIDs)
            } else {
                refreshSessionList()
            }
        case .session(let sessionID, let inner):
            handle(inner, in: sessionID, seq: seq)
        case .dropped(_, let sessionID, let blockID):
            if let sessionID { fetchView(sessionID) }
            if blockID == nil { refreshSessionList() }
            // The lost event may have been a status report.
            if let binding = blockID.flatMap({ paneViews[$0]?.rexPaneBinding }) { readProgramStatus(for: binding) }
        case .promptRequested(let callID, let action, let prompt, let timeoutMs):
            showPrompt(callID: callID, action: action, prompt: prompt, timeoutMs: timeoutMs)
        case .promptEnded(let callID):
            prompts.end(callID: callID)
        case .performRequested(let request):
            perform(request)
        case .callRequested(let call):
            relay(call)
        case .creatorsChanged(let version):
            if let channel, version > (creators?.generation ?? 0) { refreshCreators(on: channel) }
        case .statusChanged(let version):
            if let version, version <= (serverStatus?.pluginsGeneration ?? 0) { return }
            guard let channel else { return }
            Task { [weak self] in
                guard let reply = try? await channel.request("server.status", RexEmptyPayload(), as: RexServerStatus.self),
                      let self, self.channel === channel, reply.seq >= self.statusSequence else { return }
                self.serverStatus = reply.value
                self.statusSequence = reply.seq
            }
        case .keymapChanged:
            if let channel { refreshServerActions(on: channel) }
        case .hostsChanged, .unknown:
            break
        }
    }

    private func handle(_ event: RexSessionEvent, in sessionID: String, seq: Int) {
        if case .labelChanged(let label) = event {
            guard seq > sessionList.sequence else { return }
            sessionList.replace(sessions.map {
                $0.sessionId == sessionID ? RexSessionSummary(sessionId: sessionID, label: label) : $0
            }, at: seq)
            for tab in tabs.values where tab.rexSessionId == sessionID { tab.rexSessionLabel = label }
            return
        }
        guard attachedSessionIDs.contains(sessionID) else {
            // The view can change between the attach snapshot and its delivery.
            if event.requiresViewRefresh, attachments[sessionID] != nil { viewRefetchWanted.insert(sessionID) }
            return
        }
        switch event {
        case .blockAvailabilityChanged:
            fetchView(sessionID)
        case .viewChanged(let revision):
            if revision > (views[sessionID]?.revision ?? -1) { fetchView(sessionID) }
        case .labelChanged:
            break
        case .blockOwnerChanged(let blockID, let owner, _, _):
            // Bookkeeping only: the pane's grid follows the block's stream,
            // which this event is not ordered with.
            blockOwners[blockID] = owner
        case .blockEvent(let blockEvent):
            handle(blockEvent, seq: seq)
        case .blockClosed(let blockID):
            // Transferring a window closes its blocks in the source session.
            guard paneViews[blockID]?.rexPaneBinding?.sessionID == sessionID else { return }
            blockStreams.removeValue(forKey: blockID)?.stop(end: false)
        case .activeWindowChanged, .blockCreated, .windowCreated, .windowClosed, .windowLabelChanged, .unknown:
            // The view that follows carries these.
            break
        }
    }

    private func refreshSessionList() {
        Task { [weak self] in try? await self?.readSessions() }
    }

    func readSessions() async throws {
        guard let channel else { throw RexError.closed }
        let reply = try await channel.request("session.list", RexEmptyPayload(), as: RexSessionListResult.self)
        guard self.channel === channel else { throw RexError.closed }
        updateSessionList(reply.value.sessions ?? [], at: reply.seq)
    }

    private func updateSessionList(_ list: [RexSessionSummary], at seq: Int) {
        guard seq >= sessionList.sequence else { return }
        let previous = Set(sessionList.ids)
        sessionList.replace(list, at: seq)
        let live = Set(sessionList.ids)
        for id in previous.subtracting(live) { sessionDisappeared(id) }
        let labels = Dictionary(list.map { ($0.sessionId, $0.label) }, uniquingKeysWith: { _, last in last })
        for tab in tabs.values {
            if let id = tab.rexSessionId, let label = labels[id] { tab.rexSessionLabel = label }
        }
        attachedSessionIDs = sessionList.ordered(attachedSessionIDs)
        // A refresh recovers missed creations but respects a deliberate detach
        // until the next connection or an explicit Join All.
        if alwaysJoinAllSessions { joinMissingSessions(excluding: previous) }
    }

    private func sessionDisappeared(_ id: String) {
        attachments.removeValue(forKey: id)?.cancel()
        sessionWindowIds[id] = nil
        viewRefetchWanted.remove(id)
        guard attachedSessionIDs.contains(id) else { return }
        attachedSessionIDs.removeAll { $0 == id }
        removeSession(id)
    }

    /// Reads a session's view again. One read at a time for each session; a
    /// change that arrives meanwhile asks for one more.
    func fetchView(_ sessionID: String) {
        guard let channel, attachedSessionIDs.contains(sessionID) else { return }
        guard !windowPlacements.contains(sessionID), viewFetches.insert(sessionID).inserted else {
            viewRefetchWanted.insert(sessionID)
            return
        }
        let generation = self.generation
        Task { [weak self] in
            let reply = try? await channel.request(
                "session.view", RexSessionRef(sessionId: sessionID), as: RexSessionView.self)
            guard let self, self.generation == generation, self.channel === channel else { return }
            self.viewFetches.remove(sessionID)
            if self.windowPlacements.contains(sessionID) {
                self.viewRefetchWanted.insert(sessionID)
                return
            }
            if let reply { self.apply(reply.value) }
            if self.viewRefetchWanted.remove(sessionID) != nil { self.fetchView(sessionID) }
        }
    }

    func finishPlacement(_ ids: Set<String>, on channel: RexControlChannel) {
        guard self.channel === channel else { return }
        windowPlacements.release(ids)
        for id in ids where viewRefetchWanted.remove(id) != nil { fetchView(id) }
    }

    /// Direct reads, like background refreshes, must wait for transfers.
    func showCurrentView(_ sessionID: String) async throws {
        guard let channel else { throw RexError.closed }
        try await windowPlacements.acquire([sessionID])
        defer { finishPlacement([sessionID], on: channel) }
        try await readPlacedView(sessionID, on: channel)
    }

    /// Read the final view while the action still owns the session.
    func readPlacedView(_ sessionID: String, on channel: RexControlChannel) async throws {
        guard self.channel === channel, attachedSessionIDs.contains(sessionID) else {
            throw RexActionFailure.refused("rootshell is not showing that session")
        }
        viewRefetchWanted.remove(sessionID)
        do {
            let reply = try await channel.request(
                "session.view", RexSessionRef(sessionId: sessionID), as: RexSessionView.self)
            guard self.channel === channel else { throw RexError.closed }
            apply(reply.value)
        } catch {
            // Give the ordinary refresh path a chance to recover a missed view.
            if self.channel === channel { viewRefetchWanted.insert(sessionID) }
            throw error
        }
    }

    // MARK: - Sessions

    private enum OpenRequest: Equatable {
        case session(String)
        case label(String)
        case preferred
        case restore([String], selectedWindow: String?)
    }

    /// A request for a server that already has a controller, including a
    /// second saved gateway returning while the first is still connecting.
    func openRequestedSessions(sessionID: String? = nil, label: String? = nil,
                               joinMode: RexSessionJoinMode? = nil, restoring saved: SerializableRexConnection? = nil) {
        // A second profile can reuse this transport. Keep tabs the user
        // already opened, and apply the new choice to subsequent joins.
        if let joinMode { profileJoinMode = joinMode }
        else if profileJoinMode == nil { profileJoinMode = saved?.sessionJoinMode }
        adoptFontSizes(saved?.fontSizes ?? [:])
        let request: OpenRequest?
        if let ids = saved?.sessionIDs {
            request = .restore(ids, selectedWindow: saved?.selectedWindowID)
        } else if let sessionID {
            request = .session(sessionID)
        } else {
            request = label.map(OpenRequest.label) ?? (joinMode != nil ? .preferred : nil)
        }
        if let request, isActive, channel != nil {
            handle(request)
            if joinMode != nil, alwaysJoinAllSessions { joinAllSessions() }
            return
        }
        if let request, !queuedOpens.contains(request) { queuedOpens.append(request) }
        if saved == nil { showStatusTab() }
        if case .failed = phase, !isConnecting { retryNow() }
    }

    /// Transfer the pending destination before the old route closes. A
    /// different scene or a user who has moved on keeps its own selection.
    func adoptRestoreSelection(in model: TabsModel, from source: UUID?, window: String?, status: Bool) {
        guard model === tabsModel, let gatewayTabID, model.tab(withID: gatewayTabID) != nil else { return }
        if let source {
            guard let window, model.pendingRexWindow(for: source) == window else { return }
        } else {
            guard model.selectedTabID == nil, window != nil || status else { return }
        }
        if let window, let tab = tabs[window], model.tab(withID: tab.id) === tab {
            model.selectedTabID = tab.id
            model.pendingScrollToTabID = tab.id
            return
        }
        if let window { model.pendingProjection = .rex(gatewayUUID, windowID: window) }
        revealGatewayTab()
        model.selectedTabID = gatewayTabID
    }

    /// Sizes from another route to this server. A pane already here keeps its own.
    private func adoptFontSizes(_ sizes: [String: Double]) {
        restoredFontSizes.merge(sizes.filter { paneViews[$0.key] == nil }) { own, _ in own }
    }

    /// The sizes a relaunch should bring back: the panes' own, and those
    /// still waiting for a pane whose block may yet appear.
    private var fontSizesForPersistence: [String: Double]? {
        var sizes = restoredFontSizes
        if clientID != nil, !sizes.isEmpty {
            let listed = Set(views.values.flatMap(\.windows).flatMap(\.blocks).map(\.blockId))
            sizes = sizes.filter { listed.contains($0.key) }
        }
        for (blockID, view) in paneViews { sizes[blockID] = view.fontSizeOverride }
        return sizes.isEmpty ? nil : sizes
    }

    /// Called only after both routes have reported the same instance.
    private func absorb(_ duplicate: RexController) {
        adoptFontSizes(duplicate.fontSizesForPersistence ?? [:])
        var requests: [OpenRequest] = []
        let incomingProfile = duplicate.profileJoinMode != nil && !duplicate.isRestoringSavedState && duplicate.clientID == nil
        if incomingProfile || profileJoinMode == nil { profileJoinMode = duplicate.profileJoinMode }
        if let ids = duplicate.restoreSessionIDs {
            if duplicate.isRestoringSavedState {
                requests.append(.restore(ids, selectedWindow: duplicate.restoreSelectedWindowID))
            } else {
                requests += ids.map(OpenRequest.session)
            }
        } else if !duplicate.attachedSessionIDs.isEmpty {
            requests.append(.restore(duplicate.attachedSessionIDs, selectedWindow: nil))
        }
        if let label = duplicate.wantedSessionLabel { requests.append(.label(label)) }
        else if incomingProfile { requests.append(.preferred) }
        requests += duplicate.queuedOpens

        // Leave a carrying terminal and its auto-attach preference intact.
        // A dedicated status pane has no shell to return to.
        let closeStatusPane = duplicate.closeGatewayTab
        if let model = duplicate.tabsModel, model === tabsModel {
            if let window = duplicate.restoreSelectedWindowID {
                adoptRestoreSelection(in: model, from: duplicate.gatewayUUID, window: window, status: false)
            } else if closeStatusPane != nil, model.selectedTabID == duplicate.gatewayTabID,
                      let gatewayTabID {
                revealGatewayTab()
                model.selectedTabID = gatewayTabID
            }
        }
        duplicate.stop()
        closeStatusPane?()
        if isActive, channel != nil {
            if requests.isEmpty, !duplicate.isRestoringSavedState { showStatusTab() }
            for request in requests { handle(request) }
            if incomingProfile, alwaysJoinAllSessions { joinAllSessions() }
        } else {
            // Our own bootstrap is still being applied.
            queuedOpens += requests
        }
    }

    private func handle(_ request: OpenRequest) {
        switch request {
        case .session(let id):
            attachSession(id)
        case .preferred:
            let last = RexSessionStore.sessionID(for: sessionStoreKey)
            if let session = sessions.first(where: { $0.sessionId == last }) ?? sessions.first {
                attachSession(session.sessionId)
            } else {
                showStatusTab()
            }
        case .label(let label):
            if let named = sessions.first(where: { $0.label == label }) {
                attachSession(named.sessionId)
            } else {
                createSession(label: label)
            }
        case .restore(let ids, let selectedWindow):
            for id in ids { attachSession(id, restoring: true) }
            guard let selectedWindow, restoreSelectedWindowID == selectedWindow else { return }
            // New views select through apply(). Already attached sessions
            // need no new view, and a missing window must release the hold.
            let pending = ids.compactMap { attachments[$0] }
            Task { @MainActor [weak self] in
                for task in pending { _ = await task.result }
                guard let self, self.restoreSelectedWindowID == selectedWindow else { return }
                self.selectRestoredWindowIfReady()
                self.tabsModel?.finishProjectionRestore(owner: self.gatewayUUID)
            }
        }
    }

    private var openOrJoining: Set<String> { Set(attachedSessionIDs).union(attachments.keys) }

    func isJoiningSession(_ id: String) -> Bool {
        attachments[id] != nil
    }

    var canJoinAll: Bool {
        isActive && !sessionList.missing(excluding: openOrJoining).isEmpty
    }

    func joinAllSessions() {
        guard canJoinAll else { return }
        lastActionError = nil
        joinMissingSessions(excluding: [])
    }

    private func joinMissingSessions(excluding skipped: Set<String>) {
        for id in sessionList.missing(excluding: openOrJoining.union(skipped)) {
            attachSession(id, restoring: true)
        }
    }

    /// Creation events, user requests and automatic joins can all name the
    /// same session. Share one request but keep each explicit selection.
    private func attachment(to id: String) -> Task<Void, Error> {
        guard isActive, let channel else { return Task { throw RexError.closed } }
        if let pending = attachments[id] { return pending }
        let task = Task { [weak self] in
            guard let self else { throw RexError.closed }
            // Removed tasks are cancelled and may already have a replacement.
            defer {
                if !Task.isCancelled {
                    self.attachments[id] = nil
                    // Used by the first view, or no use after a failure.
                    self.sessionWindowIds[id] = nil
                }
            }
            try Task.checkCancellation()
            guard self.channel === channel, self.isActive else { throw RexError.closed }
            guard !self.attachedSessionIDs.contains(id) else { return }
            let reply = try await channel.request(
                "session.attach", RexSessionRef(sessionId: id), as: RexAttachResult.self)
            try Task.checkCancellation()
            guard self.channel === channel else { throw RexError.closed }
            self.attachedSessionIDs = self.sessionList.ordered(self.attachedSessionIDs + [id])
            self.apply(reply.value.view, selectActive: false)
            if self.viewRefetchWanted.remove(id) != nil { self.fetchView(id) }
        }
        attachments[id] = task
        return task
    }

    /// Shows another of the server's sessions as its own tab group.
    func attachSession(_ sessionID: String, restoring: Bool = false) {
        guard channel != nil, isActive else { return }
        // Read now: the user can be in another window when the reply comes.
        let windowId = askingWindowId
        if attachedSessionIDs.contains(sessionID) {
            showAttachedSession(sessionID, restoring: restoring, from: windowId)
            return
        }
        // An automatic join keeps the place an explicit request chose.
        if !restoring { sessionWindowIds[sessionID] = windowId }
        let pending = attachment(to: sessionID)
        let generation = self.generation
        Task { [weak self] in
            do {
                try await pending.value
                guard let self, self.generation == generation else { return }
                self.showAttachedSession(sessionID, restoring: restoring, from: windowId)
            } catch {
                guard let self, self.generation == generation, !pending.isCancelled else { return }
                self.lastActionError = Self.describe(error)
                if !restoring { self.showStatusTab() }
            }
        }
    }

    private func showAttachedSession(_ id: String, restoring: Bool, from windowId: String) {
        // Restoring an empty session must never create a shell.
        guard !restoring else { return }
        if views[id]?.windows.isEmpty == true {
            requestNewWindow(inSession: id, from: windowId)
        } else {
            selectFirstTab(of: id)
        }
    }

    func ensureAttached(_ id: String) async throws {
        if !attachedSessionIDs.contains(id) { try await attachment(to: id).value }
        guard isActive, attachedSessionIDs.contains(id) else { throw RexError.closed }
    }

    func selectSession(_ id: String, windowID: String? = nil, from windowId: String? = nil) async throws {
        let windowId = windowId ?? askingWindowId
        if !attachedSessionIDs.contains(id) { sessionWindowIds[id] = windowId }
        try await ensureAttached(id)
        if let windowID {
            guard let tab = tabs[windowID], tab.rexSessionId == id else {
                throw RexActionFailure.refused("That window is not in the requested session")
            }
            tab.show()
        } else {
            showAttachedSession(id, restoring: false, from: windowId)
        }
    }

    func moveSession(_ move: RexMoveSession, preview: [String]? = nil) {
        guard let channel, isActive else { return }
        let requestID = UUID()
        pendingSessionOrder = preview.map { (requestID, $0) }
        perform {
            defer {
                if self.pendingSessionOrder?.id == requestID {
                    self.pendingSessionOrder = nil
                }
            }
            _ = try await channel.request("session.move", move, as: RexEmptyPayload.self)
            // The response can beat the event. Confirm the order before
            // releasing the preview if the event hasn't already done so.
            if self.channel === channel, self.pendingSessionOrder?.id == requestID {
                try await self.readSessions()
            }
        }
    }

    /// Names a session; empty restores the name the server chose.
    func renameSession(_ sessionID: String, to label: String) {
        guard let channel, isActive else { return }
        perform {
            try await self.withSession(sessionID, on: channel) { _ in
                try await self.outcome(of: channel.send(
                    "session.set_label", RexSetSessionLabel(sessionId: sessionID, label: label)))
                return .retained
            }
            try await self.readSessions()
        }
    }

    private enum SessionDisposition { case retained, destroyed }

    /// Rename and close also work from a detached row. Keep an attachment
    /// only if the user opened that session while the operation ran.
    private func withSession(_ id: String, on channel: RexControlChannel,
                             work: (Bool) async throws -> SessionDisposition) async throws {
        if let pending = attachments[id] { try await pending.value }
        guard self.channel === channel else { throw RexError.closed }
        let borrowed = !attachedSessionIDs.contains(id)
        var hasWindows = views[id]?.windows.isEmpty == false
        if borrowed {
            let result = try await channel.request("session.attach", RexSessionRef(sessionId: id), as: RexAttachResult.self)
            hasWindows = !result.value.view.windows.isEmpty
        }
        var disposition = SessionDisposition.retained
        defer {
            if borrowed, disposition == .retained, self.channel === channel,
               !attachedSessionIDs.contains(id), attachments[id] == nil {
                _ = channel.send("session.detach", RexSessionRef(sessionId: id))
            }
        }
        disposition = try await work(hasWindows)
    }

    /// Empty sessions have no window the server can save for undo.
    func closeSession(_ sessionID: String) {
        guard let channel, isActive else { return }
        perform {
            do {
                try await self.withSession(sessionID, on: channel) { hasWindows in
                    try await self.outcome(of: channel.send(
                        "session.destroy", channel.closePayload(sessionId: sessionID, undoable: hasWindows)))
                    return .destroyed
                }
            } catch {
                if self.channel === channel { self.refreshSessionList() }
                throw error
            }
        }
    }

    /// Brings back what this client closed last: a pane, a tab or a session.
    func reopenClosed(from windowId: String? = nil) {
        let windowId = windowId ?? askingWindowId
        perform { try await self.undoClose(from: windowId) }
    }

    func undoClose(from windowId: String?) async throws {
        guard let channel, isActive else { throw RexError.closed }
        let reply = try await channel.request("client.undo_close", RexEmptyPayload(), as: RexUndoCloseResult.self)
        guard self.channel === channel, let id = reply.value.sessionId else { return }
        // A restored session returns at its old position. Its creation
        // event alone does not tell us that position.
        try await readSessions()
        if let window = reply.value.windowId { pendingWindows[window] = PendingWindow(windowId: windowId) }
        defer { if let window = reply.value.windowId { pendingWindows[window] = nil } }
        if attachedSessionIDs.contains(id) { try await showCurrentView(id) }
        showPendingWindows()
        try await selectSession(id, windowID: reply.value.windowId, from: windowId)
    }

    /// Asks the server for its sessions again.
    func refreshSessions() {
        perform { try await self.readSessions() }
    }

    /// Whether this connection may stop the server: only one over the
    /// server's own socket, on its machine or carried there by SSH.
    var canStopServer: Bool {
        switch endpoint {
        case .localSocket, .gateway: return true
        case .tailnet, .paired: return false
        }
    }

    /// Shuts the server down. Every program in every session ends.
    func stopServer() {
        guard let channel, isActive, canStopServer else { return }
        let generation = self.generation
        // The server can be gone before its answer arrives. Either way
        // this connection ends here: a reconnect over SSH would start the
        // server again.
        isStoppingServer = true
        Task { [weak self] in
            do {
                _ = try await channel.request("server.stop", RexEmptyPayload(), as: RexEmptyPayload.self)
                guard let self, self.generation == generation else { return }
                self.disconnect()
            } catch let refusal as RexRemoteError {
                // The server answered, and it is still running.
                guard let self, self.generation == generation else { return }
                self.isStoppingServer = false
                self.lastActionError = Self.describe(refusal)
            } catch {
                guard let self, self.generation == generation else { return }
                self.disconnect()
            }
        }
    }

    /// The server's product identifies it in the UI. Its primary listener
    /// may be unreachable here, and a rex wrapper may be the only CLI.
    func recognizeRootplex() {
        serverKind = .rootplex
        if endpoint.isLocal { serverName = serverKind.name }
    }

    private func refreshCreators(on channel: RexControlChannel) {
        Task { [weak self] in
            guard let list = try? await channel.request("block_creator.list", RexEmptyPayload(), as: RexCreatorList.self).value,
                  let self, self.channel === channel,
                  (list.generation ?? 0) >= (self.creators?.generation ?? 0) else { return }
            self.creators = list
        }
    }

    private func fetchServerVersion() {
        guard let channel else { return }
        let generation = self.generation
        Task { [weak self] in
            guard let reply = try? await channel.request("server.version", RexEmptyPayload(), as: RexServerVersion.self),
                  let self, self.generation == generation else { return }
            self.serverVersion = reply.value.rexVersion
        }
    }

    /// Runs one request for the user and reports its failure.
    func perform(_ work: @escaping @MainActor () async throws -> Void) {
        let generation = self.generation
        lastActionError = nil
        Task { [weak self] in
            do {
                guard self?.generation == generation else { return }
                try await work()
            } catch {
                guard self?.generation == generation else { return }
                self?.lastActionError = Self.describe(error)
            }
        }
    }

    /// Stops showing a session. It keeps running on the server.
    func detachSession(_ sessionID: String) {
        guard attachedSessionIDs.contains(sessionID) else { return }
        attachedSessionIDs.removeAll { $0 == sessionID }
        removeSession(sessionID)
        _ = channel?.send("session.detach", RexSessionRef(sessionId: sessionID))
    }

    /// `windowId` is the app window that asks, unless its status tab does.
    func createSession(label: String?, from windowId: String? = nil) {
        let windowId = windowId ?? askingWindowId
        perform { try await self.createAndShowSession(label: label, from: windowId) }
    }

    func createAndShowSession(label: String?, from windowId: String? = nil) async throws {
        guard let channel, isActive else { throw RexError.closed }
        let reply = try await channel.request(
            "session.create", RexSessionCreate(label: label, initialWindows: [.init(layout: .shell(cwd: nil))]),
            as: RexSessionCreated.self)
        guard self.channel === channel else { throw RexError.closed }
        let id = reply.value.sessionId
        sessionWindowIds[id] = windowId
        try await ensureAttached(id)
        // An automatic join can have attached it before the reply came.
        sessionWindowIds[id] = nil
        for window in views[id]?.windows ?? [] {
            if let tab = tabs[window.windowId] { TabPlacement.bring(tab, to: windowId, for: self) }
        }
        try await selectSession(id, from: windowId)
    }

    /// What a relaunch needs to open this connection again. `selected` is
    /// the window's selected tab.
    func connectionForPersistence(selected: TabModel?) -> SerializableRexConnection? {
        guard !didEnd else { return nil }
        // Window autosave compares the encoded endpoint byte for byte.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let endpointJSON = try? encoder.encode(endpoint) else { return nil }
        let mine = selected.flatMap { $0.isRexWindow && $0.rexGatewayUUID == gatewayUUID ? $0 : nil }
        // Until the first connect finishes, what it was asked to show is
        // still what should come back.
        let connected = clientID != nil
        let pending = restoreSelectedWindowID
        let selectedGateway = gatewayTerminal == nil && selected != nil && selected?.id == gatewayTabID && pending == nil
        return SerializableRexConnection(
            endpointJSON: endpointJSON,
            sessionIDs: connected ? attachedSessionIDs : restoreSessionIDs,
            selectedWindowID: mine?.rexWindowId ?? pending,
            selectedGateway: selectedGateway ? true : nil,
            gatewayTerminalUUID: gatewayTerminal?.uuid,
            sessionJoinMode: profileJoinMode,
            hostLabel: hostLabel,
            fontSizes: fontSizesForPersistence
        )
    }
}
