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

import Foundation
import GhosttyKit
import os
import UIKit

extension Notification.Name {
    /// Posted (object: gateway pane UUID) when a Rex controller ends.
    static let rexControllerDidEnd = Notification.Name("rexControllerDidEnd")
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
    @ObservationIgnored private(set) var endpoint: RexEndpoint
    @ObservationIgnored private weak var weakTabsModel: TabsModel?
    var tabsModel: TabsModel? { weakTabsModel }
    @ObservationIgnored let app: ghostty_app_t
    @ObservationIgnored private(set) weak var ghosttyApp: Ghostty.App?
    @ObservationIgnored let hostWindowId: String
    @ObservationIgnored var gatewayTabID: UUID?
    /// Closes the status pane's tab. Set by the window that opened it.
    @ObservationIgnored var closeGatewayTab: (() -> Void)?
    /// The user asked for the status tab while windows are showing; it
    /// hides again when they leave it.
    @ObservationIgnored var isStatusTabRequested = false
    /// The sessions a relaunch should show again, for the first connect.
    @ObservationIgnored private var restoreSessionIDs: [String]?
    /// The window tab a relaunch found selected. It takes the selection
    /// back only from this connection's own gateway tab, so a tab the user
    /// has since moved to is left alone.
    @ObservationIgnored var restoreSelectedWindowID: String?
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

    private(set) var phase: Phase = .connecting
    private(set) var serverName: String
    /// Every session on the server, in its order.
    private(set) var sessions: [RexSessionSummary] = []
    /// Sessions shown as tab groups here.
    private(set) var attachedSessionIDs: [String] = []
    /// How many windows each attached session has, for the session list.
    var windowCounts: [String: Int] = [:]
    /// The version of Rex the server runs, once it has said.
    private(set) var serverVersion: String?
    /// A session the status screen should offer to rename, or to close.
    var renameRequest: String?
    var closeRequest: String?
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
    private var isConnecting: Bool { connectingGeneration != nil && connectingGeneration == generation }
    /// Distinguishes a late callback from an earlier connection.
    @ObservationIgnored private(set) var generation = UUID()
    /// When the current control connection opened; restarts on reconnect.
    @ObservationIgnored private(set) var controlOpenedAt: Date?
    /// Tells a Connection Info request from a later controller on the same pane.
    @ObservationIgnored let connectionInfoID = UUID()

    // MARK: - Projection

    @ObservationIgnored var views: [String: RexSessionView] = [:]
    @ObservationIgnored var viewFetches: Set<String> = []
    @ObservationIgnored var viewRefetchWanted: Set<String> = []
    /// Sessions whose new window is still being moved beside its source;
    /// their views wait so the window never shows at the session's end.
    @ObservationIgnored var placingWindowSessions: Set<String> = []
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
    /// A window this client just created, to select once its tab exists.
    @ObservationIgnored var pendingSelection: String?
    /// A pane a floating-layer request should leave the keyboard in.
    @ObservationIgnored var requestedFocus: RequestedFocus?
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
        controller.restoreSessionIDs = saved?.sessionIDs
        controller.restoreSelectedWindowID = saved?.selectedWindowID
        controller.isRestoringSavedState = saved?.sessionIDs != nil
        controller.installLifecycleObservers()
        controller.connect()
        return controller
    }

    /// Live connections can match across sockets. After a disconnect the
    /// daemon may have restarted, so only the original route is reliable.
    static func reusableController(
        for target: RexEndpoint, on current: RexController? = nil, instanceID: String? = nil
    ) -> RexController? {
        func matches(_ controller: RexController) -> Bool {
            if controller.isActive, controller.channel != nil,
               let instanceID, !instanceID.isEmpty,
               let connectedID = controller.instanceID, !connectedID.isEmpty {
                return instanceID == connectedID
            }
            return controller.endpoint.matches(target)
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
        kind: RexServerKind = .rex,
        socketPath: String? = nil,
        instanceID: String? = nil,
        restoring saved: SerializableRexConnection? = nil
    ) -> RexController? {
        let endpoint = RexEndpoint.target(ssh: gateway.connectionConfig.underlyingSSHConfig, kind: kind, socketPath: socketPath)
        let current = controllers[gateway.uuid]
        if let open = reusableController(for: endpoint, on: current, instanceID: instanceID) {
            open.openRequestedSessions(sessionID: sessionID, label: sessionLabel, restoring: saved)
            return open
        }
        // A gateway can carry only one controller. Never give a session ID
        // from one daemon to the other, even when their IDs happen to match.
        if let current {
            current.lastActionError = String(localized: "Open another terminal connection to use \(kind.name) alongside \(current.serverKind.name).")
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
        controller.gatewayTerminal = gateway
        controller.gatewayTabID = gateway.containingTabID
        if let saved {
            // What a relaunch found showing comes back as it was.
            controller.restoreSessionIDs = saved.sessionIDs
            controller.restoreSelectedWindowID = saved.selectedWindowID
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
        generation = UUID()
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
        pruneAll()
        for observer in lifecycleObservers { NotificationCenter.default.removeObserver(observer) }
        lifecycleObservers.removeAll()
        Self.controllers.removeValue(forKey: gatewayUUID)
        // The carrying shell outlives the connection: it regroups by host,
        // or with another Rex connection a split of it still carries.
        if let tabsModel, let tabID = gatewayTabID, let gateway = tabsModel.tab(withID: tabID),
           !gateway.isRexGateway, gateway.rexGatewayUUID == gatewayUUID {
            gateway.rexGatewayUUID = Self.controllers.values.first { $0.gatewayTabID == tabID }?.gatewayUUID
            tabsModel.markGroupingInputsChanged(for: tabID)
        }
        gatewayTerminal?.updateRexGatewayOverlay()
        NotificationCenter.default.post(name: .rexControllerDidEnd, object: gatewayUUID)
    }

    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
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
        switch phase {
        case .reconnecting:
            // Coming back to the app is not the user asking for a server.
            // A second signal for the same resume leaves its attempt alone.
            if resuming || !isConnecting { reconnectNow() }
        case .connecting:
            // The first attempt can stall the same way, and offers no retry.
            if resuming { reconnectNow() }
        case .connected:
            attachPendingPanes()
        case .failed:
            break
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
        connectTask = Task { [weak self] in
            await self?.performConnect(generation: generation)
        }
    }

    /// Closes the control connection and what carries it, leaving the
    /// controller to connect again. Call once `generation` has moved on, so
    /// the close is not mistaken for a lost link.
    private func dropConnection() {
        let channel = self.channel
        let transport = self.transport
        guard channel != nil || transport != nil else { return }
        self.channel = nil
        self.transport = nil
        eventTask?.cancel()
        input.channelClosed()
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
        reconnectNow()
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
        do {
            let transport: any RexTransport
            if case .gateway(let host, let key, let kind, _) = endpoint {
                // The pane is gone: so is the connection that carried this.
                guard let gatewayTerminal else {
                    stop()
                    return
                }
                // Only the initial picker request pins a socket. Resolve later
                // connections with the original CLI. Automatic reconnects
                // never start a server, while Retry Connection may start one.
                let path: String
                if let discoveryPath {
                    path = discoveryPath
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
                apiMinRevision: Rex.apiRevision,
                client: helloClient,
                reconnectToken: reconnectToken
            )
            let channel: RexControlChannel
            do {
                let socket = try await transport.openSocket(path: "/api/control", subprotocol: Rex.controlSubprotocol)
                channel = try await RexControlChannel.open(
                    socket: socket, hello: hello, silenceLimit: transport.silenceLimit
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
                request.preferredSessionId = RexLastSessionStore.sessionID(for: endpoint.storeKey)
            }
            let boot = try await channel.request("session.bootstrap", request, as: RexBootstrapResult.self)
            guard self.generation == generation, !didEnd else { return }
            let status = boot.value.serverStatus
            discoveryPath = nil
            if instanceID != status.instanceId {
                serverKind = endpoint.serverKind
                serverName = endpoint.displayName
            }
            if status.isRootplex { recognizeRootplex() }
            if !status.instanceId.isEmpty,
               let other = Self.all.first(where: { $0 !== self && $0.instanceID == status.instanceId }) {
                // A failed connection's last instance ID never wins against
                // a live connection. Prefer the native socket over its alias.
                if other.isActive, other.channel != nil,
                   !other.usingCompatibilitySocket || usingCompatibilitySocket || !endpoint.isSocketRoute {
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
            apply(boot.value, baseline: boot.seq, channel: channel)
            declareClientActions(on: channel)
            // A window saved as selected that is gone now is not waited for.
            if !wasConnected { restoreSelectedWindowID = nil }
            reconnectAttempt = 0
            phase = .connected
            attachPendingPanes()
            // Input held while disconnected follows the panes' claims.
            input.attach(channel)
            fetchServerVersion()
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
        } catch {
            guard self.generation == generation, !didEnd else { return }
            // The control connection can be healthy when only the bootstrap
            // failed: it and its transport end with the attempt.
            self.generation = UUID()
            dropConnection()
            connectionFailed(error)
        }
    }

    private func apply(_ boot: RexBootstrapResult, baseline: Int, channel: RexControlChannel) {
        clientID = boot.clientId
        sessions = boot.sessions
        let expires = Date()
        tickets.removeAll()
        for ticket in boot.dataTickets ?? [] where ticket.dataRefId == Rex.terminalDataRef {
            tickets[ticket.blockId] = (ticket.ticket, expires.addingTimeInterval(Double(ticket.expiresInMs) / 1000 - 5))
        }
        let attached = boot.attached
        attachedSessionIDs = attached.map(\.view.sessionId)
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
            apply(item.view)
        }
        refreshGatewayVisibility()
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
        if isStoppingServer {
            disconnect()
            return
        }
        channel = nil
        input.channelClosed()
        keymap.cancel()
        prompts.endAll()
        relayGrants.removeAll()
        for stream in blockStreams.values { stream.stop(end: false) }
        blockStreams.removeAll()
        for session in paneSessions.values {
            session.isStreamLive = false
        }
        refreshPanePredictions()
        let transport = self.transport
        self.transport = nil
        Task { await transport?.shutdown() }
        scheduleReconnect(reason: Self.describe(error))
    }

    private func connectionFailed(_ error: Error) {
        let message = Self.describe(error)
        Self.logger.error("rex connect failed: \(message, privacy: .public)")
        if Self.isFinal(error) {
            // No retry is coming: held input would land much later.
            input.reset()
            phase = .failed(message)
            return
        }
        scheduleReconnect(reason: message)
    }

    /// Retrying cannot help until something changes.
    private static func isFinal(_ error: Error) -> Bool {
        if case RexError.incompatible = error { return true }
        if case RexError.refused(let status, _) = error, status == 403 { return true }
        if case RexPairingError.notPaired = error { return true }
        return false
    }

    private func scheduleReconnect(reason: String) {
        guard !didEnd else { return }
        phase = .reconnecting(reason)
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
            if !sessions.contains(where: { $0.sessionId == session.sessionId }) { sessions.append(session) }
        case .sessionDestroyed(let sessionID):
            sessions.removeAll { $0.sessionId == sessionID }
            if attachedSessionIDs.contains(sessionID) {
                attachedSessionIDs.removeAll { $0 == sessionID }
                removeSession(sessionID)
                refreshGatewayVisibility()
            }
        case .sessionMoved:
            refreshSessionList()
        case .session(let sessionID, let inner):
            handle(inner, in: sessionID, seq: seq)
        case .dropped(_, let sessionID, let blockID):
            if let sessionID { fetchView(sessionID) } else { refreshSessionList() }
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
        case .keymapChanged:
            if let channel { refreshServerActions(on: channel) }
        case .hostsChanged, .unknown:
            break
        }
    }

    private func handle(_ event: RexSessionEvent, in sessionID: String, seq: Int) {
        guard attachedSessionIDs.contains(sessionID) else { return }
        switch event {
        case .viewChanged(let revision):
            if revision > (views[sessionID]?.revision ?? -1) { fetchView(sessionID) }
        case .labelChanged(let label):
            if let index = sessions.firstIndex(where: { $0.sessionId == sessionID }) {
                sessions[index] = RexSessionSummary(sessionId: sessionID, label: label)
            }
            for tab in tabs.values where tab.rexSessionId == sessionID { tab.rexSessionLabel = label }
        case .blockOwnerChanged(let blockID, let owner, _, _):
            // Bookkeeping only: the pane's grid follows the block's stream,
            // which this event is not ordered with.
            blockOwners[blockID] = owner
        case .blockEvent(let blockEvent):
            handle(blockEvent, seq: seq)
        case .blockClosed(let blockID):
            blockStreams.removeValue(forKey: blockID)?.stop(end: false)
        case .activeWindowChanged, .blockCreated, .windowCreated, .windowClosed, .windowLabelChanged, .unknown:
            // The view that follows carries these.
            break
        }
    }

    private func refreshSessionList() {
        guard let channel else { return }
        let generation = self.generation
        Task { [weak self] in
            guard let reply = try? await channel.request("session.list", RexEmptyPayload(), as: RexSessionListResult.self),
                  let self, self.generation == generation else { return }
            self.sessions = reply.value.sessions ?? []
        }
    }

    /// Reads a session's view again. One read at a time for each session; a
    /// change that arrives meanwhile asks for one more.
    func fetchView(_ sessionID: String) {
        guard let channel, attachedSessionIDs.contains(sessionID) else { return }
        guard !placingWindowSessions.contains(sessionID), viewFetches.insert(sessionID).inserted else {
            viewRefetchWanted.insert(sessionID)
            return
        }
        let generation = self.generation
        Task { [weak self] in
            let reply = try? await channel.request(
                "session.view", RexSessionRef(sessionId: sessionID), as: RexSessionView.self)
            guard let self, self.generation == generation else { return }
            self.viewFetches.remove(sessionID)
            if let reply { self.apply(reply.value) }
            if self.viewRefetchWanted.remove(sessionID) != nil { self.fetchView(sessionID) }
        }
    }

    /// Reads a session's view and applies it before returning, for an
    /// action that is done only once the change shows.
    func showCurrentView(_ sessionID: String) async throws {
        guard let channel, attachedSessionIDs.contains(sessionID) else {
            throw RexActionFailure.refused("rootshell is not showing that session")
        }
        let generation = self.generation
        let reply = try await channel.request(
            "session.view", RexSessionRef(sessionId: sessionID), as: RexSessionView.self)
        guard self.generation == generation else { throw RexActionFailure.refused("rootshell is not connected") }
        apply(reply.value)
    }

    // MARK: - Sessions

    private enum OpenRequest: Equatable {
        case session(String)
        case label(String)
        case restore([String], selectedWindow: String?)
    }

    /// A request for a server that already has a controller, including a
    /// second saved gateway returning while the first is still connecting.
    func openRequestedSessions(sessionID: String? = nil, label: String? = nil,
                               restoring saved: SerializableRexConnection? = nil) {
        let request: OpenRequest?
        if let ids = saved?.sessionIDs {
            request = .restore(ids, selectedWindow: saved?.selectedWindowID)
        } else if let sessionID {
            request = .session(sessionID)
        } else {
            request = label.map(OpenRequest.label)
        }
        if let request, isActive, channel != nil {
            handle(request)
            return
        }
        if let request, !queuedOpens.contains(request) { queuedOpens.append(request) }
        if saved == nil { showStatusTab() }
        if case .failed = phase, !isConnecting { retryNow() }
    }

    /// Called only after both routes have reported the same instance.
    private func absorb(_ duplicate: RexController) {
        var requests: [OpenRequest] = []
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
        requests += duplicate.queuedOpens

        // Leave a carrying terminal and its auto-attach preference intact.
        // A dedicated status pane has no shell to return to.
        let closeStatusPane = duplicate.closeGatewayTab
        duplicate.stop()
        closeStatusPane?()
        if isActive, channel != nil {
            if requests.isEmpty { showStatusTab() }
            for request in requests { handle(request) }
        } else {
            // Our own bootstrap is still being applied.
            queuedOpens += requests
        }
    }

    private func handle(_ request: OpenRequest) {
        switch request {
        case .session(let id):
            attachSession(id)
        case .label(let label):
            if let named = sessions.first(where: { $0.label == label }) {
                attachSession(named.sessionId)
            } else {
                createSession(label: label)
            }
        case .restore(let ids, let selectedWindow):
            for id in ids { attachSession(id, restoring: true, selectedWindow: selectedWindow) }
        }
    }

    /// Shows another of the server's sessions as its own tab group.
    func attachSession(_ sessionID: String, restoring: Bool = false, selectedWindow: String? = nil) {
        guard let channel, isActive else { return }
        if attachedSessionIDs.contains(sessionID) {
            showAttachedSession(sessionID, restoring: restoring, selectedWindow: selectedWindow)
            return
        }
        let generation = self.generation
        Task { [weak self] in
            do {
                let reply = try await channel.request(
                    "session.attach", RexSessionRef(sessionId: sessionID), as: RexAttachResult.self)
                guard let self, self.generation == generation else { return }
                if !self.attachedSessionIDs.contains(sessionID) { self.attachedSessionIDs.append(sessionID) }
                self.apply(reply.value.view)
                self.refreshGatewayVisibility()
                self.showAttachedSession(sessionID, restoring: restoring, selectedWindow: selectedWindow)
            } catch {
                guard let self, self.generation == generation else { return }
                self.lastActionError = Self.describe(error)
                if !restoring { self.showStatusTab() }
            }
        }
    }

    private func showAttachedSession(_ id: String, restoring: Bool, selectedWindow: String?) {
        if restoring {
            // Restoring an empty session must not create a shell.
            if let selectedWindow, let tab = tabs[selectedWindow], tab.rexSessionId == id {
                tabsModel?.selectedTabID = tab.id
                tabsModel?.pendingScrollToTabID = tab.id
            }
        } else if views[id]?.windows.isEmpty == true {
            requestNewWindow(inSession: id)
        } else {
            selectFirstTab(of: id)
        }
    }

    /// Names a session; empty restores the name the server chose.
    func renameSession(_ sessionID: String, to label: String) {
        guard let channel, isActive else { return }
        perform(sessionID) {
            _ = try await channel.request(
                "session.set_label", RexSetSessionLabel(sessionId: sessionID, label: label), as: RexEmptyPayload.self)
        }
    }

    /// Closes a session: every program in it ends. One showing here can be
    /// brought back for about a minute with `reopenClosed()`.
    func closeSession(_ sessionID: String) {
        guard let channel, isActive else { return }
        let attached = attachedSessionIDs.contains(sessionID)
        Task { [weak self] in
            var borrowed = false
            do {
                // The server only takes this from a client attached to the session.
                if !attached {
                    _ = try await channel.request(
                        "session.attach", RexSessionRef(sessionId: sessionID), as: RexAttachResult.self)
                    borrowed = true
                }
                _ = try await channel.request(
                    "session.destroy", RexSessionDestroy(sessionId: sessionID, undoable: attached),
                    as: RexEmptyPayload.self)
            } catch {
                guard let self else { return }
                // The attach was only for the close. A session that is
                // still there must not stay attached behind a row that
                // says it is not open; one that did close has nothing to
                // detach, and the server says so.
                if borrowed, !self.attachedSessionIDs.contains(sessionID) {
                    _ = channel.send("session.detach", RexSessionRef(sessionId: sessionID))
                }
                self.lastActionError = Self.describe(error)
                self.refreshSessionList()
            }
        }
    }

    /// Brings back what this client closed last: a pane, a tab or a session.
    func reopenClosed() {
        guard let channel, isActive else { return }
        let generation = self.generation
        Task { [weak self] in
            do {
                let reply = try await channel.request("client.undo_close", RexEmptyPayload(), as: RexUndoCloseResult.self)
                guard let self, self.generation == generation, let sessionID = reply.value.sessionId else { return }
                self.pendingSelection = reply.value.windowId
                if self.attachedSessionIDs.contains(sessionID) {
                    self.fetchView(sessionID)
                } else {
                    self.attachSession(sessionID)
                }
            } catch {
                self?.lastActionError = Self.describe(error)
            }
        }
    }

    /// Asks the server for its sessions again.
    func refreshSessions() {
        refreshSessionList()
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
    private func perform(_ sessionID: String, _ work: @escaping @Sendable () async throws -> Void) {
        Task { [weak self] in
            do {
                try await work()
            } catch {
                self?.lastActionError = Self.describe(error)
            }
        }
    }

    /// Stops showing a session. It keeps running on the server.
    func detachSession(_ sessionID: String) {
        guard attachedSessionIDs.contains(sessionID) else { return }
        attachedSessionIDs.removeAll { $0 == sessionID }
        removeSession(sessionID)
        refreshGatewayVisibility()
        _ = channel?.send("session.detach", RexSessionRef(sessionId: sessionID))
    }

    func createSession(label: String?) {
        guard let channel, isActive else { return }
        let generation = self.generation
        Task { [weak self] in
            do {
                let reply = try await channel.request(
                    "session.create",
                    RexSessionCreate(label: label, initialWindows: [.init(layout: .shell(cwd: nil))]),
                    as: RexSessionCreated.self)
                guard let self, self.generation == generation else { return }
                self.attachSession(reply.value.sessionId)
            } catch {
                self?.lastActionError = Self.describe(error)
            }
        }
    }

    /// What a relaunch needs to open this connection again. `selected` is
    /// the window's selected tab.
    func connectionForPersistence(selected: TabModel?) -> SerializableRexConnection? {
        guard !didEnd, let endpointJSON = try? JSONEncoder().encode(endpoint) else { return nil }
        let mine = selected.flatMap { $0.isRexWindow && $0.rexGatewayUUID == gatewayUUID ? $0 : nil }
        // Until the first connect finishes, what it was asked to show is
        // still what should come back.
        let connected = clientID != nil
        return SerializableRexConnection(
            endpointJSON: endpointJSON,
            sessionIDs: connected ? attachedSessionIDs : restoreSessionIDs,
            selectedWindowID: connected ? mine?.rexWindowId : restoreSelectedWindowID,
            gatewayTerminalUUID: gatewayTerminal?.uuid
        )
    }
}

nonisolated struct RexSessionRef: Encodable, Sendable {
    let sessionId: String
}

nonisolated struct RexSessionListResult: Decodable, Sendable {
    let sessions: [RexSessionSummary]?
}
