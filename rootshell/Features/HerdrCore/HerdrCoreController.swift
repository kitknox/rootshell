//
//  HerdrCoreController.swift
//  rootshell
//
//  Drives one herdr-core (`hc`) connection for a gateway pane. herdr-core
//  keeps a flat list of terminals that outlive their viewers; the gateway
//  shows that list under the Herdr app's spaces and tabs, and opening one
//  attaches it as a native tab over the same `hc connect` channel. Closing
//  the tab detaches; the program keeps running in the core.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import GhosttyKit
import Observation
import os
import UIKit

extension Notification.Name {
    /// Posted (object: gateway terminal UUID) when a herdr-core controller ends.
    static let herdrCoreDidEnd = Notification.Name("herdrCoreDidEnd")
}

@MainActor
@Observable
final class HerdrCoreController {

    nonisolated static let logger = Logger(subsystem: "com.kk2.rootshell", category: "HerdrCoreController")

    // MARK: - Registry

    @ObservationIgnored private static var controllers: [UUID: HerdrCoreController] = [:]

    static func controller(forGateway uuid: UUID) -> HerdrCoreController? {
        controllers[uuid]
    }

    static func controller(for view: Ghostty.TerminalView) -> HerdrCoreController? {
        if let binding = view.herdrCorePaneBinding { return controllers[binding.gatewayUUID] }
        return view.herdrCoreController
    }

    static func controller(forTab tab: TabModel) -> HerdrCoreController? {
        guard tab.isHerdrCoreWindow, let owner = tab.owningGatewayTerminalUUID else { return nil }
        return controllers[owner]
    }

    static var all: [HerdrCoreController] { Array(controllers.values) }

    // MARK: - Identity

    @ObservationIgnored let gatewayUUID: UUID
    @ObservationIgnored private(set) weak var gateway: Ghostty.TerminalView?
    @ObservationIgnored private weak var weakTabsModel: TabsModel?
    var tabsModel: TabsModel? { weakTabsModel }
    @ObservationIgnored let app: ghostty_app_t
    @ObservationIgnored private(set) weak var ghosttyApp: Ghostty.App?
    /// `hc connect --session`; nil is the default session.
    @ObservationIgnored let sessionName: String?
    @ObservationIgnored private(set) var hostWindowId: String
    @ObservationIgnored private(set) var gatewayTabID: UUID?

    // MARK: - Published state

    enum Phase: Equatable {
        case connecting
        case connected
        /// Lost the connection; retrying with backoff.
        case reconnecting(String)
        case missing
        case needsUpdate(String)
    }

    private(set) var phase: Phase = .connecting {
        didSet {
            switch phase {
            case .connected: link.confirm()
            case .connecting, .reconnecting: link.suspect(.reconnecting)
            case .missing, .needsUpdate: link.fail()
            }
        }
    }
    @ObservationIgnored private(set) lazy var link = MultiplexerLinkMonitor(gatewayUUID: gatewayUUID) { "herdr-core" }
    private(set) var rows: [HerdrCoreTerminalStore.Row] = []
    /// `rows` arranged as the Herdr app shows them. Assigned only when it changes.
    private(set) var outline = HerdrCoreOutline()
    private(set) var coreName: String?
    private(set) var coreVersion: String?
    /// The connected core's permanent id.
    var coreID: String? { hello?.core.id }
    private(set) var templates: [HerdrCore.TemplateInfo] = []
    /// Addresses currently open as tabs.
    private(set) var openAddresses: Set<String> = []
    var showFinished = false {
        didSet { refreshRows() }
    }
    var lastActionError: String?
    /// The gateway shows its shell instead of the terminal list.
    var showsShell = false {
        didSet { gateway?.updateHerdrCoreGatewayOverlay() }
    }
    private(set) var didEnd = false

    var isActive: Bool { phase == .connected && !didEnd }
    var showsGatewayCard: Bool { !didEnd && !showsShell }

    // MARK: - Connection state

    @ObservationIgnored private(set) var channel: HerdrCoreChannel?
    @ObservationIgnored private(set) var hello: HerdrCore.HelloResult?
    @ObservationIgnored private var store = HerdrCoreTerminalStore()
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectAttempt = 0
    /// Distinguishes a late callback from an earlier connection.
    @ObservationIgnored private var generation = UUID()

    // MARK: - Space documents

    @ObservationIgnored private var topology = HerdrCoreTopology()
    /// Every added machine, and those whose spaces are shown.
    @ObservationIgnored private var knownMachines: Set<String> = []
    @ObservationIgnored private var spaceMachines: Set<String> = []
    /// Machines (nil: the dialed core) whose document is being read, and
    /// those whose document changed since that read began.
    @ObservationIgnored private var readingDocuments: Set<String?> = []
    @ObservationIgnored private var staleDocuments: Set<String?> = []

    // MARK: - Open terminals

    @ObservationIgnored private(set) var tabs: [String: TabModel] = [:]
    @ObservationIgnored private(set) var views: [String: Ghostty.TerminalView] = [:]
    @ObservationIgnored private(set) var sessions: [String: HerdrCorePaneSession] = [:]
    /// The session each in-flight attach belongs to: a closed-and-reopened
    /// tab gets a new session, and a late completion must not clear its attempt.
    @ObservationIgnored private var attaching: [String: HerdrCorePaneSession] = [:]

    // MARK: - Lifecycle

    private init?(gateway: Ghostty.TerminalView, tabsModel: TabsModel, sessionName: String?) {
        guard let app = gateway.appPtr else { return nil }
        self.gatewayUUID = gateway.uuid
        self.gateway = gateway
        self.weakTabsModel = tabsModel
        self.app = app
        self.ghosttyApp = gateway.ghosttyApp
        self.sessionName = sessionName
        self.hostWindowId = gateway.windowId
        self.showFinished = SettingsStore.shared.value(Settings.Multiplexer.herdrCoreShowFinished)
    }

    /// Creates the controller for a gateway and connects. Idempotent.
    @discardableResult
    static func start(on gateway: Ghostty.TerminalView, tabsModel: TabsModel, sessionName: String?) -> HerdrCoreController? {
        if let existing = controllers[gateway.uuid] {
            existing.showsShell = false
            return existing
        }
        guard let controller = HerdrCoreController(gateway: gateway, tabsModel: tabsModel, sessionName: sessionName) else {
            return nil
        }
        controllers[gateway.uuid] = controller
        gateway.herdrCoreController = controller
        installObservers()
        controller.markGatewayTab()
        controller.connect()
        gateway.updateHerdrCoreGatewayOverlay()
        return controller
    }

    private func markGatewayTab() {
        guard let gateway, let tabID = gateway.containingTabID,
              let tab = tabsModel?.tab(withID: tabID) else { return }
        gatewayTabID = tab.id
        tab.isHerdrCoreGateway = true
    }

    /// The user left herdr-core for the gateway shell: a transport reconnect
    /// must not cover it again until they ask.
    func detach() {
        gateway?.herdrCoreAutoAttachSuppressed = true
        stop()
    }

    /// Ends the connection and closes every tab it opened. The terminals keep
    /// running in the core.
    func stop() {
        guard !didEnd else { return }
        didEnd = true
        link.confirm()
        tabsModel?.finishProjectionRestore(owner: gatewayUUID)
        releaseKeepPendingInput()
        connectTask?.cancel()
        reconnectTask?.cancel()
        eventTask?.cancel()
        let closing = channel
        channel = nil
        if let closing { Task { await closing.close() } }
        attaching.removeAll()
        for session in sessions.values { _ = session.takePendingInput() }
        // Cleared first, so each view's teardown below finds no session to detach.
        for session in sessions.values { session.streamChannel = nil }
        sessions.removeAll()
        if let tabsModel {
            for tab in tabs.values {
                tab.playCloseEffect()
                tab.closeMultiplexerLocalPanes()
            }
            let removed = Set(tabs.values.map(\.id))
            if let selected = tabsModel.selectedTabID, removed.contains(selected) {
                tabsModel.selectedTabID = gatewayTabID
            }
            tabsModel.tabs.removeAll { removed.contains($0.id) }
        }
        for view in views.values { view.cleanup(reason: .userClose) }
        tabs.removeAll()
        views.removeAll()
        openAddresses.removeAll()
        if let gatewayTabID, let tab = tabsModel?.tab(withID: gatewayTabID) {
            tab.isHerdrCoreGateway = false
        }
        Self.controllers.removeValue(forKey: gatewayUUID)
        if gateway?.herdrCoreController === self {
            gateway?.herdrCoreController = nil
        }
        gateway?.updateHerdrCoreGatewayOverlay()
        NotificationCenter.default.post(name: .herdrCoreDidEnd, object: gatewayUUID)
    }

    /// Ask every connection to go first on quit so the core sees EOF.
    static func closeAllForTermination() {
        for controller in all {
            if let channel = controller.channel { Task.detached { await channel.close() } }
        }
    }

    @ObservationIgnored private static var observers: [NSObjectProtocol] = []

    private static func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                for controller in all { controller.applicationDidBecomeActive() }
            }
        })
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                for controller in all { controller.updateFocus(appActive: false) }
            }
        })
        observers.append(center.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { closeAllForTermination() }
        })
    }

    var gatewayConnectionInfo: ConnectionInfo? {
        .gateway(of: gateway?.session)
    }

    // MARK: - Connect

    private var connectCommand: String {
        HerdrCoreLaunchCommand.connectLine(session: sessionName)
    }

    func connect() {
        guard !didEnd, connectTask == nil else { return }
        connectTask = Task { [weak self] in
            await self?.performConnect()
            self?.connectTask = nil
        }
    }

    private func performConnect() async {
        guard let gateway, !didEnd else { return }
        guard HerdrChannelFactory.canOpen(for: gateway) else {
            scheduleReconnect(reason: String(localized: "Waiting for the connection"))
            return
        }
        let generation = UUID()
        self.generation = generation
        var opening: HerdrCoreChannel?
        do {
            TmuxController.gatewayTrzszSession(for: gateway.session)?.enableControlModeKeepPendingInput()
            let pipe = try await HerdrChannelFactory.open(command: connectCommand, on: gateway)
            let gatewayUUID = self.gatewayUUID
            let channel = HerdrCoreChannel(pipe: pipe) { error in
                Task { @MainActor in
                    guard let controller = HerdrCoreController.controller(forGateway: gatewayUUID),
                          controller.generation == generation else { return }
                    controller.channelDidClose(error)
                }
            }
            opening = channel
            let hello = try await channel.open()
            guard !didEnd, !Task.isCancelled else {
                await channel.close()
                return
            }
            self.channel = channel
            // A different core (wiped state, another machine) reuses addresses
            // from t1: an open tab must never reattach to someone else's t1.
            if let previous = self.hello, previous.core.id != hello.core.id {
                Self.logger.info("herdr-core identity changed (\(previous.core.id) -> \(hello.core.id)); closing open tabs")
                for session in sessions.values { session.endedRemotely() }
                topology = HerdrCoreTopology()
            }
            self.hello = hello
            coreName = hello.core.name
            coreVersion = hello.version
            Self.logger.info("herdr-core open: \(hello.version) core=\(hello.core.name) features=\(hello.features.joined(separator: ","))")

            let subscription = try await channel.request(
                "events.subscribe", HerdrCore.SubscribeParams(), as: HerdrCore.SubscribeResult.self
            )
            guard self.channel === channel else { return }
            store.reset(seq: subscription.seq, terminals: subscription.terminals)
            // Terminals that ended or went away while disconnected close their tabs.
            for (address, session) in sessions where store.terminals[address]?.isLive != true {
                session.endedRemotely()
            }
            if let eventChannel = subscription.channel {
                startEvents(on: channel, streamChannel: eventChannel, generation: generation)
            }
            reconnectAttempt = 0
            phase = .connected
            lastActionError = nil
            // Nothing asked over the previous connection answers anymore.
            readingDocuments.removeAll()
            staleDocuments.removeAll()
            refreshRows()
            reattachOpenSessions()
            reloadSpaces()
            if let tabsModel, case .core(let target) = tabsModel.pendingProjection,
               target.gatewayTerminalUUID == gatewayUUID {
                if tabsModel.selectedTabID == gatewayTabID,
                   target.matches(core: hello.core.id, terminal: store.terminals[target.address]) {
                    open(target.address)
                }
                tabsModel.finishProjectionRestore(owner: gatewayUUID)
            }
            loadTemplates()
        } catch {
            if let opening { await opening.close() }
            guard !didEnd else { return }
            channel = nil
            Self.logger.error("herdr-core connect failed: \(error.localizedDescription)")
            switch error {
            case HerdrCoreError.missing:
                phase = .missing
                tabsModel?.finishProjectionRestore(owner: gatewayUUID)
                releaseKeepPendingInput()
            case let error as HerdrCoreError where error.needsUpdate:
                phase = .needsUpdate(error.localizedDescription)
                tabsModel?.finishProjectionRestore(owner: gatewayUUID)
                releaseKeepPendingInput()
            default:
                scheduleReconnect(reason: error.localizedDescription)
            }
        }
    }

    private func startEvents(on channel: HerdrCoreChannel, streamChannel: UInt32, generation: UUID) {
        eventTask?.cancel()
        let (stream, continuation) = AsyncStream.makeStream(of: HerdrCore.Notification.self)
        let lines = HerdrCoreLineSplitter()
        let handler = HerdrCoreStreamHandler(
            onData: { data in
                for line in lines.append(data) {
                    do {
                        if let notification = try HerdrCore.decodeNotification(line) {
                            continuation.yield(notification)
                        }
                    } catch {
                        HerdrCoreController.logger.warning("herdr-core event: \(error.localizedDescription)")
                    }
                }
            },
            onClose: { _ in continuation.finish() }
        )
        eventTask = Task { [weak self] in
            for await notification in stream {
                guard let self, self.generation == generation else { return }
                self.handle(notification)
            }
        }
        Task { await channel.register(channel: streamChannel, handler: handler) }
    }

    private func channelDidClose(_ error: Error?) {
        guard !didEnd else { return }
        Self.logger.info("herdr-core connection closed: \(error?.localizedDescription ?? "EOF")")
        channel = nil
        eventTask?.cancel()
        for session in sessions.values {
            session.streamChannel = nil
            _ = session.takePendingInput()
        }
        attaching.removeAll()
        scheduleReconnect(reason: error?.localizedDescription ?? String(localized: "Connection closed"))
    }

    private func scheduleReconnect(reason: String) {
        guard !didEnd, reconnectTask == nil else { return }
        phase = .reconnecting(reason)
        tabsModel?.revealRestoringGateway(owner: gatewayUUID)
        let delay = min(30.0, pow(2.0, Double(reconnectAttempt)))
        reconnectAttempt += 1
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            self.connect()
        }
    }

    /// A user-initiated retry skips the backoff.
    func retryNow() {
        guard !didEnd, channel == nil else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        phase = .connecting
        connect()
    }

    private func applicationDidBecomeActive() {
        guard !didEnd else { return }
        guard channel != nil else {
            link.suspect(.reconnecting, resuming: true)
            retryNow()
            return
        }
        updateFocus(appActive: true)
        verifyConnection()
    }

    /// The gateway's session was replaced and is ready to carry the channel.
    func gatewayDidReconnect() {
        guard case .reconnecting = phase else { return }
        retryNow()
    }

    /// Asks the core for anything and waits: the channel shares the gateway's
    /// connection, so opening another would not get through sooner.
    private func verifyConnection() {
        guard isActive, let channel else { return }
        link.verify(isCurrent: { [weak self] in self?.isActive == true && self?.channel === channel }) {
            do {
                _ = try await channel.request(
                    "templates.list", HerdrCore.EmptyParams(), as: HerdrCore.TemplatesResult.self, timeout: .seconds(5))
                return .answered
            } catch HerdrCoreError.timedOut {
                return .waiting
            } catch HerdrCoreError.closed {
                return .lost
            } catch {
                // A core without the method still answered.
                return .answered
            }
        }
    }

    // MARK: - Events

    private func handle(_ notification: HerdrCore.Notification) {
        let previousStates = Dictionary(uniqueKeysWithValues: store.terminals.map { ($0.key, $0.value.status?.state) })
        let effect = store.apply(notification)
        switch effect {
        case .none:
            return
        case .documentChanged(let name, let machine):
            guard name == nil || name == HerdrCoreLayoutDocument.name else { return }
            if let machine, knownMachines.insert(machine).inserted {
                // Added since the machines were listed.
                reloadSpaces()
            } else if machine.map(spaceMachines.contains) ?? true {
                readDocument(on: machine)
            }
            return
        case .restarted(let address):
            // The old stream closed with the loss; follow the new shell.
            if let session = sessions[address] {
                session.streamChannel = nil
                attach(session)
            }
        case .removed(let address):
            sessions[address]?.endedRemotely()
        case .statusChanged(let address, let previous):
            noteStatusChange(address: address, previous: previous)
        case .reset:
            // Only terminals known before the snapshot can have changed.
            for (address, previous) in previousStates where store.terminals[address]?.status?.state != previous {
                noteStatusChange(address: address, previous: previous)
            }
            // A snapshot replaces events that may have ended or restarted a
            // terminal with an open tab.
            for (address, session) in sessions {
                if store.terminals[address]?.isLive != true {
                    session.endedRemotely()
                } else if session.streamChannel == nil {
                    attach(session)
                }
            }
            // Snapshots carry no documents, and an added machine's link
            // coming back is reported this way too.
            reloadSpaces()
        case .added(let address), .updated(let address):
            // A relay can announce a recovered terminal as `created` again
            // instead of `restarted`; an open tab without a stream follows it.
            if let session = sessions[address], session.streamChannel == nil {
                attach(session)
            }
        case .ended(let address):
            // Lost or finished: keys typed for the old program never reach a
            // replacement shell, and an attach still in flight is retired.
            guard let session = sessions[address] else { break }
            _ = session.takePendingInput()
            if attaching[address] === session {
                session.attemptID = UUID()
                endAttempt(session)
            }
            // Final with no stream left to carry a CLOSE (a kept terminal that
            // was waiting, then had keep turned off): end the tab here.
            if store.terminals[address]?.isLive == false, session.streamChannel == nil {
                session.endedRemotely()
            }
        }
        refreshRows()
    }

    private func refreshRows() {
        rows = store.rows(includeFinished: showFinished)
        refreshOutline()
    }

    func terminal(_ address: String) -> HerdrCore.Terminal? {
        store.terminals[address]
    }

    var hiddenFinishedCount: Int {
        store.terminals.values.filter { !$0.isLive }.count
    }

    // MARK: - Spaces

    /// Reads every machine's document again.
    private func reloadSpaces() {
        guard let channel, let methods = hello?.methods, methods.contains("doc.get") else { return }
        readDocument(on: nil)
        guard methods.contains("machine.list") else { return }
        Task { [weak self] in
            guard let machines = try? await channel.request(
                "machine.list", HerdrCore.EmptyParams(), as: HerdrCore.MachinesResult.self).machines,
                let self, self.channel === channel else { return }
            let shown = machines.filter { $0.temporary != true }
            self.knownMachines = Set(machines.map(\.name))
            self.spaceMachines = Set(shown.map(\.name))
            self.topology.documents = self.topology.documents.filter { $0.key.map(self.spaceMachines.contains) ?? true }
            self.refreshOutline()
            for machine in shown where machine.isConnected { self.readDocument(on: machine.name) }
        }
    }

    /// One read at a time per machine, so replies cannot arrive out of order
    /// and a burst of changes costs one more read. A failed read keeps the
    /// last good document.
    private func readDocument(on machine: String?) {
        guard let channel, isActive, hello?.methods.contains("doc.get") ?? false else { return }
        guard readingDocuments.insert(machine).inserted else {
            staleDocuments.insert(machine)
            return
        }
        Task { [weak self] in
            var document: HerdrCore.DocumentResult<HerdrCoreLayoutDocument>?
            do {
                document = try await channel.request(
                    "doc.get", HerdrCore.DocumentParams(name: HerdrCoreLayoutDocument.name, on: machine),
                    as: HerdrCore.DocumentResult<HerdrCoreLayoutDocument>.self)
            } catch {
                Self.logger.info("herdr-core spaces on \(machine ?? "this core") unavailable: \(error.localizedDescription)")
            }
            guard let self, self.channel === channel else { return }
            self.readingDocuments.remove(machine)
            if let document {
                self.topology.documents[machine] = document.value
                self.refreshOutline()
            }
            if self.staleDocuments.remove(machine) != nil { self.readDocument(on: machine) }
        }
    }

    private func refreshOutline() {
        let next = topology.outline(rows: rows)
        guard next != outline else { return }
        outline = next
        applyOutlineToTabs()
    }

    /// Open tabs take the names and the order Herdr gives them.
    private func applyOutlineToTabs() {
        for (address, tab) in tabs {
            let name = outline.tabName(of: address)
            guard tab.herdrCoreTabName != name else { continue }
            tab.herdrCoreTabName = name
            if let name {
                tab.applyResolvedTitle(name)
            } else {
                // Observing replaces this once the program has set a title.
                if let terminal = store.terminals[address] { tab.title = terminal.displayName }
                tab.startObserving()
            }
        }
        orderTabs()
    }

    /// Puts open tabs in Herdr's order, in the places they already hold.
    private func orderTabs() {
        guard let tabsModel, !outline.spaces.isEmpty else { return }
        let wanted = outline.addresses.compactMap { tabs[$0] }
        let wantedIDs = Set(wanted.map(\.id))
        let slots = tabsModel.tabs.indices.filter { wantedIDs.contains(tabsModel.tabs[$0].id) }
        guard slots.count == wanted.count else { return }
        let current = slots.map { tabsModel.tabs[$0] }
        // Hover moves are local until drop.
        guard !current.contains(where: {
            TabTransferCoordinator.shared.isActiveDrag(sourceWindowId: hostWindowId, tabID: $0.id)
        }) else { return }
        if !current.elementsEqual(wanted, by: { $0 === $1 }) {
            var reordered = tabsModel.tabs
            for (slot, tab) in zip(slots, wanted) { reordered[slot] = tab }
            tabsModel.tabs = reordered
        }
        // A remembered drag in the grouped tab bar must not mask Herdr's order,
        // even when the backing array already follows it.
        tabsModel.synchronizeGroupOrder(wanted.map(\.id), in: .herdrCore(ownerID: gatewayUUID))
    }

    /// The name given to a terminal's tab in Herdr, else the program's own.
    func title(of terminal: HerdrCore.Terminal) -> String {
        outline.tabName(of: terminal.address) ?? terminal.displayName
    }

    // MARK: - Tabs

    /// Opens `address` as a tab, or selects the tab already showing it.
    /// Returns the tab, so a caller with its own selection path (the sidebar)
    /// can use it.
    @discardableResult
    func open(_ address: String) -> UUID? {
        guard let tabsModel else { return nil }
        if let tab = tabs[address], tabsModel.tabs.contains(where: { $0 === tab }) {
            tabsModel.selectedTabID = tab.id
            return tab.id
        }
        guard let ghosttyApp, let terminal = store.terminals[address], terminal.isLive else { return nil }
        let view = Ghostty.TerminalView(app, ghosttyApp: ghosttyApp, connectionConfig: .local(), windowId: hostWindowId)
        view.setOverlayOwnsKeyboard(tabsModel.overlayOwnsKeyboard)
        view.herdrCorePaneBinding = .init(gatewayUUID: gatewayUUID, address: address)
        let tab = TabModel(terminalView: view, title: title(of: terminal), windowId: hostWindowId)
        tab.isHerdrCoreWindow = true
        tab.herdrCoreAddress = address
        tab.herdrCoreTabName = outline.tabName(of: address)
        tab.owningGatewayTerminalUUID = gatewayUUID
        view.containingTabID = tab.id
        tabs[address] = tab
        views[address] = view
        openAddresses.insert(address)
        tabsModel.tabs.insert(tab, at: insertionIndex(in: tabsModel))
        orderTabs()
        tabsModel.selectedTabID = tab.id
        tabsModel.pendingScrollToTabID = tab.id
        return tab.id
    }

    /// After the gateway and the tabs this controller already opened.
    private func insertionIndex(in model: TabsModel) -> Int {
        let owned = Set(tabs.values.map(\.id)).union(gatewayTabID.map { [$0] } ?? [])
        if let last = model.tabs.lastIndex(where: { owned.contains($0.id) }) {
            return last + 1
        }
        return model.tabs.count
    }

    /// A tab closed locally (its surface went away).
    func forget(_ address: String) {
        tabs.removeValue(forKey: address)
        views.removeValue(forKey: address)
        openAddresses.remove(address)
    }

    // MARK: - Pane sessions

    func makePaneSession(for binding: Ghostty.TerminalView.HerdrCorePaneBinding) -> HerdrCorePaneSession? {
        guard binding.gatewayUUID == gatewayUUID, !didEnd else { return nil }
        return HerdrCorePaneSession(controller: self, address: binding.address)
    }

    func paneSessionDidStart(_ session: HerdrCorePaneSession) {
        guard !didEnd else { return }
        sessions[session.address] = session
        attach(session)
    }

    func paneSessionDidStop(_ session: HerdrCorePaneSession) {
        guard sessions[session.address] === session else { return }
        sessions.removeValue(forKey: session.address)
        endAttempt(session)
        if let stream = session.streamChannel, let channel {
            Task { await channel.detach(channel: stream) }
        }
        session.streamChannel = nil
        forget(session.address)
    }

    /// The program ended: the surface closes through the ordinary session-end path.
    func paneSessionDidEnd(_ session: HerdrCorePaneSession) {
        guard sessions[session.address] === session else { return }
        sessions.removeValue(forKey: session.address)
        endAttempt(session)
        forget(session.address)
    }

    private func endAttempt(_ session: HerdrCorePaneSession) {
        if attaching[session.address] === session { attaching.removeValue(forKey: session.address) }
    }

    private func reattachOpenSessions() {
        for session in sessions.values where session.streamChannel == nil {
            attach(session)
        }
    }

    private func attach(_ session: HerdrCorePaneSession) {
        let address = session.address
        guard let channel, isActive, attaching[address] == nil,
              let view = views[address], let size = view.surfaceSize,
              size.columns > 0, size.rows > 0 else { return }
        guard let terminal = store.terminals[address], terminal.isLive, !terminal.isAwaitingRestart else {
            // Nothing to deliver keys to until a new shell exists.
            _ = session.takePendingInput()
            return
        }
        attaching[address] = session
        let attempt = UUID()
        session.attemptID = attempt
        let resumed = session.hasAttached
        var params = HerdrCore.AttachParams(
            terminal: address, cols: Int(size.columns), rows: Int(size.rows),
            history: SettingsStore.shared.value(Settings.Multiplexer.herdrCoreHistoryLines),
            display: display(for: view)
        )
        if resumed { params.resumed = true }
        let generation = self.generation
        Task { [weak self] in
            do {
                let result = try await channel.request("terminal.attach", params, as: HerdrCore.AttachResult.self)
                guard let self, self.generation == generation else {
                    await channel.detach(channel: result.channel)
                    return
                }
                guard session.attemptID == attempt else {
                    // The program was lost while this attach was in flight.
                    await channel.detach(channel: result.channel)
                    return
                }
                self.endAttempt(session)
                guard self.sessions[address] === session, session.isRunning else {
                    await channel.detach(channel: result.channel)
                    return
                }
                // The paint resets the screen but not scrollback, and the
                // history it replays would otherwise repeat what is there.
                if resumed { session.outputSink.emit(Data("\u{1b}[H\u{1b}[2J\u{1b}[3J".utf8)) }
                session.hasAttached = true
                session.streamChannel = result.channel
                session.automaticInput = (result.automatic_input ?? false)
                    && (self.hello?.features.contains("automatic_input") ?? false)
                session.lastSentGrid = (params.cols, params.rows)
                session.lastSentDisplay = params.display
                session.lastSentFocus = nil
                let sink = session.outputSink
                let stream = result.channel
                let handler = HerdrCoreStreamHandler(
                    onData: { sink.emit($0) },
                    onClose: { [weak self] payload in
                        Task { @MainActor [weak self] in
                            self?.streamDidClose(address: address, stream: stream, payload: payload)
                        }
                    }
                )
                // Keys typed while the attach was in flight go first, before the
                // await below lets newer keys through; the core accepts input as
                // soon as it has answered.
                let early = session.takePendingInput()
                if !early.isEmpty { self.send(early, from: session, automatic: false) }
                await channel.register(channel: stream, handler: handler)
                self.updateFocus(of: session)
                // The surface may have resized while the attach was in flight.
                if let size = self.views[address]?.surfaceSize {
                    self.paneGridDidChange(session, cols: Int(size.columns), rows: Int(size.rows))
                }
            } catch {
                guard let self, self.generation == generation, session.attemptID == attempt else { return }
                self.endAttempt(session)
                _ = session.takePendingInput()
                session.attachFailed = true
                Self.logger.error("herdr-core attach \(address) failed: \(error.localizedDescription)")
                guard self.sessions[address] === session else { return }
                if let error = error as? HerdrCoreError,
                   error.kind == HerdrCore.ErrorKind.notFound.rawValue || error.kind == HerdrCore.ErrorKind.finished.rawValue {
                    session.endedRemotely()
                } else if case .closed = error as? HerdrCoreError {
                    // The reconnect path reattaches.
                } else {
                    self.lastActionError = error.localizedDescription
                }
            }
        }
    }

    private func streamDidClose(address: String, stream: UInt32, payload: Data) {
        guard let session = sessions[address], session.streamChannel == stream else { return }
        session.streamChannel = nil
        guard !payload.isEmpty else {
            // No reason: a relay lost the path (or capabilities changed) and
            // the core expects the viewer to attach again. A dropped
            // connection also lands here; the reconnect path reattaches then.
            if channel != nil { attach(session) }
            return
        }
        guard let reason = try? HerdrCore.decoder.decode(HerdrCore.CloseReason.self, from: payload) else { return }
        Self.logger.info("herdr-core stream \(address) closed: \(reason.reason ?? "?")")
        // An exit with a code and a kill are final; anything else is a loss,
        // after which a kept terminal gets a new shell. The CLOSE can beat the
        // `finished` event, so judge by its own exit code.
        if store.terminals[address]?.keep == true, reason.reason != "killed", reason.exit_code == nil {
            // `restarted` reattaches.
            session.outputSink.emit(Data("\r\n\u{1b}[2m[herdr-core: waiting for a new shell]\u{1b}[0m\r\n".utf8))
            return
        }
        session.endedRemotely()
    }

    /// Local output was dropped (the renderer fell behind): a resumed
    /// attach replaces the screen and scrollback.
    func repaint(_ address: String) {
        guard let session = sessions[address], let stream = session.streamChannel, let channel else { return }
        session.streamChannel = nil
        Task { await channel.detach(channel: stream) }
        attach(session)
    }

    /// Control mode asked tssh to keep input typed during an outage; the
    /// plain shell left behind must go back to the user's setting.
    private func releaseKeepPendingInput() {
        TmuxController.gatewayTrzszSession(for: gateway?.session)?.disableControlModeKeepPendingInput()
    }

    // MARK: - Input, size, focus

    func send(_ data: Data, from session: HerdrCorePaneSession, automatic: Bool) {
        guard !data.isEmpty else { return }
        guard let stream = session.streamChannel, let channel else {
            // Typed before the attach answered; sent once it does.
            // Only while an attach is under way or about to start for a live
            // program; a lost one must not get them replayed into its new shell.
            let terminal = store.terminals[session.address]
            let firstAttachDue = !session.hasAttached && !session.attachFailed && isActive
                && terminal?.isLive == true && terminal?.isAwaitingRestart == false
            if !automatic, attaching[session.address] === session || firstAttachDue {
                session.holdPendingInput(data)
            }
            return
        }
        let kind: HerdrCoreWire.Kind = automatic && session.automaticInput ? .automaticInput : .data
        channel.send(HerdrCoreWire.encode(channel: stream, kind: kind, payload: data))
    }

    func paneGridDidChange(_ session: HerdrCorePaneSession, cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        guard let stream = session.streamChannel, let channel else {
            // Not attached yet: the first surface size starts the attach.
            if session.streamChannel == nil, sessions[session.address] === session { attach(session) }
            return
        }
        if let last = session.lastSentGrid, last.cols == cols, last.rows == rows { return }
        session.lastSentGrid = (cols, rows)
        channel.send(HerdrCoreWire.resize(channel: stream, cols: cols, rows: rows))
    }

    /// Selection moved: the visible terminal gains focus (and with it the
    /// size, if another viewer had it), the rest lose it.
    func selectedTabDidChange() {
        updateFocus(appActive: UIApplication.shared.applicationState != .background)
    }

    /// A window gained or lost focus without a tab change.
    func windowFocusDidChange() {
        selectedTabDidChange()
    }

    static func selectedTabDidChange(in model: TabsModel) {
        for controller in all where controller.weakTabsModel === model {
            controller.selectedTabDidChange()
        }
    }

    private func updateFocus(appActive: Bool) {
        for session in sessions.values { updateFocus(of: session, appActive: appActive) }
    }

    private func updateFocus(of session: HerdrCorePaneSession, appActive: Bool = true) {
        guard let stream = session.streamChannel, let channel,
              let tab = tabs[session.address] else { return }
        // Only the focused window may claim: two windows can show the same
        // terminal, and the core sizes it for whichever viewer gained focus last.
        let focused = appActive && tabsModel?.selectedTabID == tab.id
            && views[session.address]?.isInFocusedWindow == true
        if focused, let view = views[session.address] {
            let display = display(for: view)
            if display != session.lastSentDisplay, let json = try? HerdrCore.encoder.encode(display) {
                session.lastSentDisplay = display
                channel.send(HerdrCoreWire.encode(channel: stream, kind: .facts, payload: json))
            }
        }
        guard session.lastSentFocus != focused else { return }
        session.lastSentFocus = focused
        channel.send(HerdrCoreWire.focus(channel: stream, gained: focused))
    }

    /// The surface's theme or font changed.
    func displayDidChange(for view: Ghostty.TerminalView) {
        guard let address = view.herdrCorePaneBinding?.address, let session = sessions[address] else { return }
        updateFocus(of: session)
    }

    private func display(for view: Ghostty.TerminalView) -> HerdrCore.Display {
        var display = HerdrCore.Display()
        // The gateway is not a pane and gets no theme delivery; any open pane shares it.
        if let theme = view.herdrHostTheme ?? views.values.lazy.compactMap(\.herdrHostTheme).first {
            display.fg = Self.hex(theme.foreground)
            display.bg = Self.hex(theme.background)
            display.cursor = display.fg
        }
        if let size = view.surfaceSize, size.cell_width_px > 0, size.cell_height_px > 0 {
            display.cell = [Int(size.cell_width_px), Int(size.cell_height_px)]
        }
        return display
    }

    private static func hex(_ color: HerdrHostTheme.RGB) -> String {
        String(format: "#%02x%02x%02x", color.r, color.g, color.b)
    }

    // MARK: - Commands

    /// Starts the host's shell (or `argv`) in a new terminal and opens it.
    /// `source`, a listed terminal's address, puts it on the same machine and,
    /// from a Herdr space, in a new tab of that space and in the same folder
    /// unless `cwd` is given.
    func newTerminal(argv: [String]? = nil, cwd: String? = nil, near source: String? = nil) {
        guard let channel, isActive else { return }
        let size = gateway?.surfaceSize
        var params = HerdrCore.RunParams(argv: argv, cwd: cwd)
        if let source, let terminal = store.terminals[source] {
            params.place(near: terminal, in: outline.space(of: source))
        }
        if let size, size.columns > 0, size.rows > 0 {
            params.size = .init(cols: Int(size.columns), rows: Int(size.rows))
        }
        if let gateway { params.display = display(for: gateway) }
        Task { [weak self] in
            do {
                let record = try await channel.request("terminal.run", params, as: HerdrCore.Terminal.self, timeout: .seconds(90))
                guard let self else { return }
                if self.store.terminals[record.address] == nil {
                    self.store.upsert(record)
                    self.refreshRows()
                }
                self.open(record.address)
            } catch {
                self?.lastActionError = error.localizedDescription
            }
        }
    }

    func runTemplate(_ template: HerdrCore.TemplateInfo) {
        newTerminal(argv: [template.name])
    }

    /// `core` is the core the user confirmed against; after a reconnect to a
    /// different core the same address names another terminal.
    func kill(_ address: String, core: String? = nil) {
        guard let channel else { return }
        if let core, hello?.core.id != core {
            lastActionError = String(localized: "herdr-core changed; \(address) was not killed")
            return
        }
        Task { [weak self] in
            do {
                try await channel.request("terminal.kill", HerdrCore.TerminalTarget(terminal: address), timeout: .seconds(30))
            } catch {
                self?.lastActionError = error.localizedDescription
            }
        }
    }

    func setKeep(_ address: String, keep: Bool) {
        guard let channel else { return }
        Task { [weak self] in
            do {
                try await channel.request("terminal.keep", HerdrCore.KeepParams(terminal: address, keep: keep))
            } catch {
                self?.lastActionError = error.localizedDescription
            }
        }
    }

    func remove(_ address: String) {
        guard let channel else { return }
        Task { [weak self] in
            do {
                try await channel.request("terminal.rm", HerdrCore.TerminalTarget(terminal: address))
            } catch {
                self?.lastActionError = error.localizedDescription
            }
        }
    }

    private func loadTemplates() {
        guard let channel, hello?.methods.contains("templates.list") ?? false else { return }
        Task { [weak self] in
            let result = try? await channel.request("templates.list", HerdrCore.EmptyParams(), as: HerdrCore.TemplatesResult.self)
            self?.templates = (result?.templates ?? []).filter { $0.error == nil }
        }
    }

    /// Writes `data` beside the terminal (`terminal.put`), returning the
    /// path the program can read it at.
    func put(_ data: Data, name: String, into address: String) async throws -> String {
        guard let channel, hello?.methods.contains("terminal.put") ?? false else { throw HerdrCoreError.closed }
        // One frame carries the whole base64 request; past the core's limit it
        // would be refused at the reader and take every open stream with it.
        guard data.count <= Self.maxPutBytes else { throw HerdrCoreError.tooLarge(limit: Self.maxPutBytes) }
        let params = HerdrCore.PutParams(terminal: address, name: name, data: data.base64EncodedString())
        return try await channel.request("terminal.put", params, as: HerdrCore.PutResult.self, timeout: .seconds(120)).path
    }

    /// herdr-core's `terminal.put` limit (8 MB raw), which also keeps the
    /// base64 request inside one 16 MiB frame.
    static let maxPutBytes = 8 * 1024 * 1024

    var supportsPut: Bool { isActive && (hello?.methods.contains("terminal.put") ?? false) }

    // MARK: - Status

    /// Open terminals report through their own surface (OSC 7501 is in the
    /// stream); the rest notify from here, on each change into a state the
    /// policy covers. Callers skip records first seen in a snapshot.
    private func noteStatusChange(address: String, previous: String?) {
        guard let terminal = store.terminals[address], let state = terminal.status?.state,
              state != previous, sessions[address] == nil else { return }
        let status: AgentAttentionStatus = switch state {
        case "blocked": .blocked
        case "done": .done
        case "error": .failed
        default: .unknown
        }
        guard status != .unknown, AgentNotificationPolicy.current.allows(status),
              let gatewayTabID else { return }
        let name = title(of: terminal)
        let title: String = switch status {
        case .blocked: String(localized: "\(name) needs input")
        case .failed: String(localized: "\(name) reported an error")
        default: String(localized: "\(name) finished")
        }
        let body = terminal.status?.msg.flatMap { $0.isEmpty ? nil : $0 } ?? terminal.workingDirectory
        _ = NotificationManager.shared.scheduleAgentNotification(
            title: title,
            body: body,
            subtitle: coreName.map { "herdr-core · \($0)" } ?? "herdr-core",
            tabID: gatewayTabID,
            surfaceID: gatewayUUID,
            requestIdentifier: "herdr-core-\(gatewayUUID.uuidString)-\(address)",
            threadIdentifier: "herdr-core-\(gatewayUUID.uuidString)"
        )
    }
}

/// Splits an event stream's DATA frames into whole lines.
nonisolated final class HerdrCoreLineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var reader = HerdrCoreWire.LineReader(maxLineBytes: 16 * 1024 * 1024)

    func append(_ data: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        reader.append(data)
        var lines: [Data] = []
        do {
            while let line = try reader.nextLine() {
                if !line.isEmpty { lines.append(line) }
            }
        } catch {
            // An unterminated runaway line: drop it rather than grow forever.
            reader = HerdrCoreWire.LineReader(maxLineBytes: 16 * 1024 * 1024)
        }
        return lines
    }
}
