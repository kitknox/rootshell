//
//  TabsModel.swift
//  rootshell
//
//  @Observable tab models, so a per-tab title or health change invalidates only
//  the views that read that tab rather than all of MainView.
//
//  TabModel mirrors its focused terminal's `$title` and `$connectionHealth`
//  between `startObserving()` and `stopObserving()`.
//

import Foundation
import Combine
import SwiftUI
import GhosttyKit
import os
#if canImport(Darwin)
import Darwin
#endif

// MARK: - Tab Grouping

nonisolated struct TabGroupID: Hashable, Codable, Sendable, Identifiable {
    nonisolated enum Kind: String, Codable, Sendable {
        case local
        case browser
        case remoteHost
        case remoteDomain
        case remoteNetwork
        case tmux
        case herdr
        case herdrCore
        case rex
        case other
    }

    let kind: Kind
    let value: String

    var id: String { rawValue }

    var rawValue: String {
        switch kind {
        case .local: return "local"
        case .browser: return "browser"
        case .remoteHost: return "host:\(value)"
        case .remoteDomain: return "domain:\(value)"
        case .remoteNetwork: return "network:\(value)"
        case .tmux: return "tmux:\(value)"
        case .herdr: return "herdr:\(value)"
        case .herdrCore: return "herdr-core:\(value)"
        case .rex: return "rex:\(value)"
        case .other: return "other:\(value)"
        }
    }

    init(kind: Kind, value: String) {
        self.kind = kind
        self.value = value
    }

    init?(rawValue: String) {
        switch rawValue {
        case "local": self = .local
        case "browser": self = .browser
        default:
            let parts = rawValue.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { return nil }
            let kinds: [String: Kind] = [
                "host": .remoteHost, "domain": .remoteDomain, "network": .remoteNetwork, "tmux": .tmux,
                "herdr": .herdr, "herdr-core": .herdrCore, "rex": .rex, "other": .other,
            ]
            guard let kind = kinds[parts[0]] else { return nil }
            self.init(kind: kind, value: parts[1])
        }
    }

    static func herdr(ownerID: UUID) -> TabGroupID {
        TabGroupID(kind: .herdr, value: ownerID.uuidString.lowercased())
    }

    var herdrOwnerID: UUID? {
        kind == .herdr ? UUID(uuidString: value) : nil
    }

    static func herdrCore(ownerID: UUID) -> TabGroupID {
        TabGroupID(kind: .herdrCore, value: ownerID.uuidString.lowercased())
    }

    /// One attached session of the Rex connection a gateway pane owns.
    static func rex(ownerID: UUID, sessionID: String) -> TabGroupID {
        TabGroupID(kind: .rex, value: ownerID.uuidString.lowercased() + "/" + sessionID)
    }

    static let local = TabGroupID(kind: .local, value: "local")

    static let browser = TabGroupID(kind: .browser, value: "browser")

    static func remoteHost(_ host: String) -> TabGroupID {
        TabGroupID(kind: .remoteHost, value: normalizeHost(host))
    }

    static func remoteDomain(_ domain: String) -> TabGroupID {
        TabGroupID(kind: .remoteDomain, value: normalizeHost(domain))
    }

    static func remoteNetwork(_ network: String) -> TabGroupID {
        TabGroupID(kind: .remoteNetwork, value: network.lowercased())
    }

    static func tmux(ownerID: UUID) -> TabGroupID {
        TabGroupID(kind: .tmux, value: ownerID.uuidString.lowercased())
    }

    static func other(_ value: String) -> TabGroupID {
        TabGroupID(kind: .other, value: value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    var tmuxOwnerID: UUID? {
        kind == .tmux ? UUID(uuidString: value) : nil
    }

    var title: String {
        switch kind {
        case .local:
            return String(localized: "Local Shell", comment: "Tab group title for local terminals")
        case .browser:
            return String(localized: "Browser", comment: "Tab group title for browser tabs")
        case .remoteHost, .remoteDomain, .remoteNetwork:
            return value
        case .tmux:
            return "tmux"
        case .herdr:
            return "herdr"
        case .herdrCore:
            return "herdr-core"
        case .rex:
            return "Rex"
        case .other:
            return value.isEmpty ? String(localized: "Other", comment: "Tab group title for uncategorized terminals") : value
        }
    }

    static func normalizeHost(_ host: String) -> String {
        let trimmed = host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
            return String(trimmed.dropFirst().dropLast()).lowercased()
        }
        return trimmed.lowercased()
    }

    static func registrableDomain(for host: String) -> String? {
        let normalized = normalizeHost(host)
        guard !normalized.isEmpty,
              !normalized.hasSuffix(".local"),
              !normalized.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }),
              !normalized.contains(":") else { return nil }
        let parts = normalized.split(separator: ".").map(String.init)
        guard parts.count >= 3 else { return nil }
        return parts.suffix(2).joined(separator: ".")
    }

    static func ipNetworkGroup(for host: String) -> String? {
        let normalized = normalizeHost(host)
        if let ipv4 = ipv4NetworkGroup(for: normalized) {
            return ipv4
        }
        return ipv6NetworkGroup(for: normalized)
    }

    private static func ipv4NetworkGroup(for host: String) -> String? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard let value = Int(part), value >= 0, value <= 255 else { return nil }
            octets.append(value)
        }
        return "\(octets[0]).\(octets[1]).\(octets[2]).0/24"
    }

    private static func ipv6NetworkGroup(for host: String) -> String? {
        #if canImport(Darwin)
        var address = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6, $0, &address) }) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        guard bytes.count >= 8 else { return nil }
        var groups: [String] = []
        for index in stride(from: 0, to: 8, by: 2) {
            let value = UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
            groups.append(String(value, radix: 16))
        }
        return groups.joined(separator: ":") + "::/64"
        #else
        return nil
        #endif
    }
}

struct TabGroup: Identifiable, Hashable {
    let id: TabGroupID
    let title: String
    let tabIDs: [UUID]
}

/// How a tmux or herdr gateway is named. Local gateways have no machine name.
struct GatewayNaming: Equatable {
    let machine: String?
    let isLocal: Bool

    /// One-line form; menus have room to name a local gateway.
    func menuComponents(session: String?) -> [String?] {
        [isLocal ? String(localized: "Local Shell", comment: "Connection type: local terminal shell") : machine, session]
    }
}

/// The label is not part of the identity, so same-named projects stay separate.
nonisolated struct ProjectGroupID: Hashable, Codable, Sendable, Identifiable {
    let hostKey: String
    let path: String
    /// For named workspaces without a directory; survives renames.
    let workspaceKey: String?

    var id: String { rawValue }
    var rawValue: String { "\(hostKey)\u{1f}\(path)" + (workspaceKey.map { "\u{1f}\($0)" } ?? "") }

    static let other = ProjectGroupID(hostKey: "", path: "")
    static let browser = ProjectGroupID(hostKey: "", path: "", workspaceKey: "browser")

    var isOther: Bool { self == .other }
    fileprivate var isProject: Bool { self != .other && self != .browser }

    init(hostKey: String?, path: String, workspaceKey: String? = nil) {
        self.hostKey = hostKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.path = AgentProjectPath.normalize(path)
        self.workspaceKey = workspaceKey
    }
}

nonisolated struct ProjectTabSection: Identifiable, Hashable, Sendable {
    let id: ProjectGroupID
    let title: String
    /// Each tab is in exactly one section, so sections can drive navigation.
    let tabIDs: [UUID]
}

nonisolated enum TabOrderMode: Equatable, Sendable {
    case flat
    case userGrouped(TabGroupID?)
    case projectGrouped
}

nonisolated struct TabOrderProjection: Equatable, Sendable {
    let mode: TabOrderMode
    let navigationTabIDs: [UUID]
    let projectSections: [ProjectTabSection]
    let activeProjectID: ProjectGroupID?
    let activeScopeTitle: String?

    var indexByID: [UUID: Int] {
        Dictionary(uniqueKeysWithValues: navigationTabIDs.enumerated().map { ($0.element, $0.offset) })
    }
}

// MARK: - TabModel

@MainActor
@Observable
final class TabModel: Identifiable {
    let id = UUID()
    let paneMove = PaneMoveState()
    /// Local pan and magnification belong to this layout, even across tab switches.
    let externalPreview = ExternalPreviewState()
    /// Text Above Effect pane backgrounds, pushed by this tab's split host.
    let paneUnderlay = PaneUnderlayModel()
    /// Stops a delayed move reply from overriding a newer focus choice.
    @ObservationIgnored private(set) var paneFocusRevision: UInt64 = 0

    var windowId: String

    /// Which server window this tab shows, for its saved place. Nil for local
    /// tabs, and for a server that is not known yet.
    @ObservationIgnored var placementKey: RemoteTabKey?

    /// The gateway of the connection that made this tab, or that this tab
    /// carries.
    var projectionOwnerID: UUID? {
        rexGatewayUUID ?? owningGatewayTerminalUUID ?? TmuxTabBadgeResolver.ownerID(for: self)
            ?? TmuxTabBadgeResolver.herdrOwnerID(for: self) ?? TabsModel.herdrCoreOwnerID(for: self)
    }

    /// Hosts the `tmux -CC` gateway surface. The tab stays visible, like iTerm2.
    var isTmuxGateway: Bool = false {
        didSet { markGroupingChanged(oldValue, isTmuxGateway) }
    }

    /// Observable mirror of `TmuxController.currentSessionName`.
    var tmuxSessionName: String? {
        didSet { markGroupingChanged(oldValue, tmuxSessionName) }
    }

    /// A projected tmux window tab; badged, unlike the gateway.
    var isTmuxWindow: Bool = false {
        didSet { markGroupingChanged(oldValue, isTmuxWindow) }
    }

    var isHerdrGateway: Bool = false {
        didSet { markGroupingChanged(oldValue, isHerdrGateway) }
    }

    var herdrSessionName: String? {
        didSet { markGroupingChanged(oldValue, herdrSessionName) }
    }

    /// Never persisted; the controller rebuilds it on reconnect.
    var isHerdrWindow: Bool = false {
        didSet { markGroupingChanged(oldValue, isHerdrWindow) }
    }

    var isHerdrCoreGateway: Bool = false {
        didSet { markGroupingChanged(oldValue, isHerdrCoreGateway) }
    }

    /// An opened herdr-core terminal. Never persisted: the terminal keeps
    /// running in the core and is reopened from the gateway's list.
    var isHerdrCoreWindow: Bool = false {
        didSet { markGroupingChanged(oldValue, isHerdrCoreWindow) }
    }
    var herdrCoreAddress: String?
    /// The name given to this terminal's tab in Herdr. While set it is the
    /// tab's title; nil lets the program name the tab.
    var herdrCoreTabName: String?

    /// Window membership is independent of sidebar overrides. One Rex
    /// connection can project windows from multiple sessions at once.
    var multiplexerWindowGroupID: TabGroupID? {
        if isRexWindow, let owner = rexGatewayUUID, let session = rexSessionId {
            return .rex(ownerID: owner, sessionID: session)
        }
        guard let owner = owningGatewayTerminalUUID else { return nil }
        if isTmuxWindow { return .tmux(ownerID: owner) }
        if isHerdrWindow { return .herdr(ownerID: owner) }
        if isHerdrCoreWindow { return .herdrCore(ownerID: owner) }
        return nil
    }

    /// A shell carrying a Rex session also serves as its gateway for tab selection.
    var isMultiplexerGateway: Bool {
        isTmuxGateway || isHerdrGateway || isHerdrCoreGateway || isRexGateway
            || (rexGatewayUUID != nil && !isRexWindow)
    }

    /// Dedicated status pane. A carrying shell has a rexGatewayUUID too,
    /// but still persists and closes as a shell.
    var isRexGateway: Bool = false {
        didSet { markGroupingChanged(oldValue, isRexGateway) }
    }

    /// A status tab in a window the connection's own is not in. It only shows
    /// the connection, so closing it does not end that.
    var isRexStatusCopy: Bool {
        isRexGateway && !splitTree.contains { $0.uuid == rexGatewayUUID }
    }

    /// A Rex window. Never persisted: the server keeps it, and the
    /// controller rebuilds its tab on reconnect.
    var isRexWindow: Bool = false {
        didSet { markGroupingChanged(oldValue, isRexWindow) }
    }
    /// The gateway pane of the Rex connection this tab belongs to: one of
    /// its windows, its status tab, or the shell that carries it.
    var rexGatewayUUID: UUID? {
        didSet { markGroupingChanged(oldValue, rexGatewayUUID) }
    }
    /// The gateway shares the active session's group without becoming a window.
    var rexGatewayGroupSessionID: String? {
        didSet { markGroupingChanged(oldValue, rexGatewayGroupSessionID) }
    }
    var rexSessionId: String? {
        didSet { markGroupingChanged(oldValue, rexSessionId) }
    }
    var rexSessionLabel: String? {
        didSet { markGroupingChanged(oldValue, rexSessionLabel) }
    }
    var rexWindowId: String?
    /// A label a person gave the window. While set it is the tab's title and
    /// pane titles do not replace it; nil lets the focused pane name the tab.
    var rexWindowLabel: String?

    /// Another herdr client sizes this tab or holds its panes. Display only.
    var herdrIsControlledElsewhere = false

    /// Workspace fields are mirrored so grouping needs no controller lookup.
    var herdrTabId: String? {
        didSet { markGroupingChanged(oldValue, herdrTabId) }
    }
    var herdrWorkspaceId: String? {
        didSet { markGroupingChanged(oldValue, herdrWorkspaceId) }
    }
    var herdrWorkspaceLabel: String? {
        didSet { markGroupingChanged(oldValue, herdrWorkspaceLabel) }
    }
    var herdrHostKey: String? {
        didSet { markGroupingChanged(oldValue, herdrHostKey) }
    }
    var herdrWorkspaceProject: AgentProjectIdentity? {
        didSet { markGroupingChanged(oldValue, herdrWorkspaceProject) }
    }

    /// Persisted so a restored placeholder can be re-matched to its window.
    var tmuxWindowId: Int? {
        didSet { markGroupingChanged(oldValue, tmuxWindowId) }
    }

    /// Stable across restore, unlike the tab UUID, so the controller can adopt
    /// its own restored placeholders.
    var owningGatewayTerminalUUID: UUID? {
        didSet { markGroupingChanged(oldValue, owningGatewayTerminalUUID) }
    }

    /// A restored tmux window tab with no live panes yet. The first reconcile
    /// adopts it; one still waiting when the resume watchdog fires is removed.
    var awaitingTmuxReconcile: Bool = false

    /// Cleared on adoption.
    var pendingTmuxWindowId: Int?

    /// `#{window_index}`, for tab order. (id=tmux-window-order)
    var tmuxWindowIndex: Int = 0

    /// Not grouping-relevant: it changes often and must not invalidate the
    /// grouping cache. (id=agent-attention)
    var attentionBadge: AgentAttentionStatus?

    /// The tab's highest-priority agent. Same grouping rule as `attentionBadge`.
    /// (id=agent-attention)
    var agentRow: AgentRowState?

    /// The focused pane's agent id, so the top tab logo matches the title.
    /// Kept apart from `agentRow` so progress ticks don't re-render the bar.
    var agentID: String?

    /// The window still lives on the server and keeps reconciling, but tab UI
    /// skips it. Set only by `TmuxController`. A hidden gateway is client-local
    /// and never enters `@hidden`. (id=tmux-hidden-windows, id=tmux-hidden-gateway)
    var isHiddenTmuxWindow: Bool = false {
        didSet { markGroupingChanged(oldValue, isHiddenTmuxWindow) }
    }

    /// Applied only after a successful reconcile; hiding at restore would strand
    /// the tab if resume failed. (id=tmux-hidden-gateway)
    @ObservationIgnored var pendingHiddenTmuxGatewayRestore: Bool = false

    /// Nil follows the global font.
    var tmuxFontSizeOverride: Double?

    /// Per-tab mirrors of `TabsModel.selectedTabID` and `displayedTabID`.
    /// Maintained in O(1) by `TabsModel` so per-tab views (`TerminalTabSlotView`,
    /// `SidebarTabRowItem`, etc.) invalidate only the outgoing and incoming tabs
    /// on a switch instead of re-evaluating all N tabs or their parent container.
    var isSelectedInWindow: Bool = false
    var isDisplayedInWindow: Bool = false

    // One authoritative tree for layout, commands and persistence. Readers
    // interested only in pane membership needn't observe every divider tick.
    @ObservationIgnored private var storedTree: SplitTree<SplitPaneView>

    var splitTree: SplitTree<SplitPaneView> {
        get {
            access(keyPath: \.splitTree)
            return storedTree
        }
        set {
            let heldLocalPanes = isHerdrWindow && storedTree.contains { $0 is any ConnectionPane }
            withMutation(keyPath: \.splitTree) {
                storedTree = newValue
                groupingRevision &+= 1
                AgentAttentionCenter.shared.topologyDidChange()
            }
            if heldLocalPanes, !newValue.contains(where: { $0 is any ConnectionPane }) {
                HerdrController.controller(forTab: self)?.localPanesDidClose()
            }
        }
    }

    /// The content host observes both ordinary tree edits and live ratios.
    var splitLayout: SplitTree<SplitPaneView> {
        access(keyPath: \.splitLayout)
        return splitTree
    }

    func resizeSplit(_ node: SplitTree<SplitPaneView>.Node, ratio: Double) {
        // Several pan samples can arrive before UIKit lays out the divider
        // again. Match its structure and preserve the latest child ratios.
        guard let current = storedTree.divider(matching: node),
              case .split(let split) = current, split.ratio != ratio else { return }
        let resized = SplitTree<SplitPaneView>.Node.split(.init(
            direction: split.direction, ratio: ratio, left: split.left, right: split.right))
        do {
            let updated = try storedTree.replace(node: current, with: resized)
            withMutation(keyPath: \.splitLayout) { storedTree = updated }
        } catch {
            Ghostty.logger.error("Failed to resize split: \(error)")
        }
    }

    /// The terminal a local pane took focus from. It may move or disappear.
    @ObservationIgnored weak var localPaneReturnTerminal: Ghostty.TerminalView?

    /// Setting this rewires title/health observation.
    var focusedPane: SplitPaneView? {
        didSet {
            guard oldValue !== focusedPane else { return }
            if isMultiplexerWindow, focusedPane is any ConnectionPane, let terminal = oldValue?.asTerminal {
                localPaneReturnTerminal = terminal
            }
            paneFocusRevision &+= 1
            groupingRevision &+= 1
            startObserving()
            AgentAttentionCenter.shared.visibilityDidChange()
        }
    }

    /// Nil when a non-terminal pane holds focus.
    var focusedTerminal: Ghostty.TerminalView? {
        get { focusedPane as? Ghostty.TerminalView }
        set {
            if let pane = focusedPane, pane is any ConnectionPane {
                pane.isLogicallyFocused = false
                pane.focusDidChange(false)
            }
            focusedPane = newValue
        }
    }

    /// Resolve the focused pane first, including tmux's transport-independent
    /// gateway. Projected windows and restored placeholders have no own session.
    var connectionInfo: ConnectionInfo? {
        if let info = (focusedPane as? any ConnectionPane)?.connectionInfo {
            return info
        }
        let terminal = focusedTerminal
        if let binding = terminal?.tmuxPaneBinding {
            return tmuxConnectionInfo(owner: binding.parentUUID,
                                      windowID: binding.windowId, paneID: binding.paneId)
        }
        if let terminal, let controller = terminal.tmuxController,
           !controller.didEnd {
            return tmuxConnectionInfo(owner: terminal.uuid, windowID: nil, paneID: nil)
        }
        if let binding = terminal?.herdrPaneBinding {
            return HerdrController.connectionInfo(gatewayUUID: binding.gatewayUUID,
                                                  tabID: binding.tabId, terminalID: binding.terminalId)
        }
        if let terminal, let controller = terminal.herdrController, !controller.didEnd {
            return controller.connectionInfo(tabID: nil, terminalID: nil)
        }
        if let binding = terminal?.herdrCorePaneBinding,
           let info = HerdrCoreController.controller(forGateway: binding.gatewayUUID)?.gatewayConnectionInfo {
            return info
        }
        if let terminal, let controller = terminal.herdrCoreController, !controller.didEnd,
           let info = controller.gatewayConnectionInfo {
            return info
        }
        if let terminal, let controller = RexController.controller(forGateway: terminal.uuid),
           controller.showsGatewayCard {
            return controller.connectionInfo()
        }
        if let info = terminal?.session?.connectionInfo { return info }
        if isTmuxWindow, let owner = owningGatewayTerminalUUID {
            return tmuxConnectionInfo(owner: owner, windowID: tmuxWindowId, paneID: nil)
        }
        if isHerdrWindow, let owner = owningGatewayTerminalUUID {
            return HerdrController.connectionInfo(gatewayUUID: owner, tabID: herdrTabId, terminalID: nil)
        }
        if isHerdrCoreWindow, let owner = owningGatewayTerminalUUID {
            return HerdrCoreController.controller(forGateway: owner)?.gatewayConnectionInfo
        }
        if isRexWindow || isRexGateway, let owner = rexGatewayUUID {
            return RexController.connectionInfo(gatewayUUID: owner, sessionID: rexSessionId, windowID: rexWindowId)
        }
        return nil
    }

    private func tmuxConnectionInfo(owner: UUID, windowID: Int?, paneID: Int?) -> ConnectionInfo {
        let gateway = TmuxWindowRegistry.gatewayView(ownerTerminalUUID: owner)
        return .tmux(TmuxConnectionInfo(
            gatewayID: owner,
            controllerID: gateway?.tmuxController?.connectionInfoID,
            windowID: windowID,
            paneID: paneID,
            openedAt: Date()
        ), transport: .gateway(of: gateway?.session))
    }

    // MARK: - Mirrored State (driven by the focused terminal's @Published properties)

    /// The session title, or the connection's display name when that is empty
    /// or "ghostty".
    var title: String = "Terminal"

    /// A menu takes a copy at presentation. Reading the backing storage
    /// avoids subscribing the entire open menu to every OSC title frame.
    var menuTitleSnapshot: String { _title }

    /// Nil for non-SSH or pre-connect.
    var connectionHealth: ConnectionHealth?

    private(set) var activeRoamProtocol: MainView.RoamProtocol = .none

    var hasActiveMoshSession: Bool { activeRoamProtocol == .mosh }

    // MARK: - Internal observation storage

    @ObservationIgnored private var observationCancellables = Set<AnyCancellable>()
    @ObservationIgnored private weak var observedTerminal: Ghostty.TerminalView?
    @ObservationIgnored private var observedTerminalHasReceivedRealTitle = true
    @ObservationIgnored private let armedTitleObservations = WeakObservationTracker()
    @ObservationIgnored private let armedHealthObservations = WeakObservationTracker()
    private(set) var groupingRevision = 0 {
        didSet { tabsModel?.tabGroupingInputsDidChange() }
    }

    /// Weak: TabsModel owns its tabs. Read for the tab-switch animation gate
    /// and to forward grouping changes.
    @ObservationIgnored weak var tabsModel: TabsModel?

    /// Latest title held back while the tab-switch gate is up.
    @ObservationIgnored private var deferredTitle: String?

    /// Leading-and-trailing throttle with bounded scroll deferral so ~10 Hz
    /// agent title spinners don't invalidate SwiftUI chrome on every frame or
    /// mid-scroll flick.
    @ObservationIgnored private var titleThrottle = TerminalTitlePublicationThrottle(
        minimumInterval: 0.2,
        maxScrollDeferral: 0.4
    )
    @ObservationIgnored private var titlePublicationTimer: Timer?

    private func markGroupingChanged<T: Equatable>(_ oldValue: T, _ newValue: T) {
        if oldValue != newValue {
            groupingRevision &+= 1
        }
    }

    func markGroupingInputsChanged() {
        groupingRevision &+= 1
    }

    // MARK: - Initialization

    init(paneView: SplitPaneView?, title: String = "Terminal", windowId: String) {
        self.windowId = windowId
        self.title = title

        if let paneView {
            self.storedTree = SplitTree(view: paneView)
            self.focusedPane = paneView
        } else {
            self.storedTree = SplitTree()
            self.focusedPane = nil
        }

        startObserving()
    }

    convenience init(terminalView: Ghostty.TerminalView? = nil, title: String = "Terminal", windowId: String, isMosh: Bool = false) {
        // `isMosh` is ignored; roam protocol is computed.
        _ = isMosh
        self.init(paneView: terminalView, title: title, windowId: windowId)
    }

    convenience init(windowId: String) {
        self.init(terminalView: nil, title: "Terminal", windowId: windowId)
    }

    init(restoringTitle title: String,
         splitTree: SplitTree<SplitPaneView>,
         focusedPane: SplitPaneView?,
         windowId: String) {
        self.windowId = windowId
        self.storedTree = splitTree
        // Order matters: this didSet fires during init and would overwrite the
        // saved title, so restore it afterwards and re-observe preserving it.
        self.focusedPane = focusedPane
        self.title = title
        startObserving(preserveExistingTitle: true)
    }

    // MARK: - Notification-driven roam-protocol refresh

    /// Catches tssh/mosh started inside a running shell, which no focus change reports.
    private func subscribeToRoamProtocolNotifications() {
        let center = NotificationCenter.default
        for name in [
            Notification.Name.ghosttyEmbeddedMoshSessionDidChange,
            Notification.Name.ghosttyEmbeddedTrzszSessionDidChange,
            Notification.Name.ghosttySessionDidChange,
        ] {
            center.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] notification in
                    guard let self else { return }
                    if self.notificationOriginatesInThisTab(notification) {
                        self.recomputeRoamProtocol()
                    }
                }
                .store(in: &observationCancellables)
        }
    }

    private func notificationOriginatesInThisTab(_ notification: Notification) -> Bool {
        if let terminal = notification.object as? Ghostty.TerminalView {
            return splitTree.contains { $0 === terminal }
        }
        #if !targetEnvironment(macCatalyst)
        // Embedded-session notifications carry the LocalShellSession.
        if let session = notification.object as? LocalShellSession {
            return splitTree.contains { $0.asTerminal?.session === session }
        }
        #endif
        return false
    }

    deinit {
        observationCancellables.removeAll()
        titlePublicationTimer?.invalidate()
    }

    // MARK: - Observation

    /// `preserveExistingTitle` keeps a restored title over the pre-connect "ghostty".
    func startObserving(preserveExistingTitle: Bool = false) {
        observationCancellables.removeAll()
        observedTerminal = nil
        cancelPendingTitlePublication()
        subscribeToScrollActivityNotifications()
        if isHerdrWindow {
            HerdrController.controller(forTab: self)?.refreshTitle(of: self)
        }
        if isRexWindow {
            RexController.controller(forTab: self)?.refreshTitle(of: self)
        }

        // The pane, not the terminal shim, so a focused non-terminal isn't skipped.
        guard let pane = focusedPane ?? splitTree.first else {
            if !isHerdrWindow, title != "Terminal" {
                title = "Terminal"
            }
            if connectionHealth != nil {
                connectionHealth = nil
            }
            recomputeRoamProtocol()
            return
        }
        guard let focusedTerminal = pane.asTerminal else {
            // Only connection panes publish a title; others keep the current one.
            if !isMultiplexerWindow, let remotePane = pane as? any ConnectionPane {
                let titlePublisher = preserveExistingTitle
                    ? remotePane.displayTitlePublisher.dropFirst().eraseToAnyPublisher()
                    : remotePane.displayTitlePublisher
                titlePublisher
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] newTitle in
                        guard let self else { return }
                        self.applyResolvedTitle(newTitle)
                    }
                    .store(in: &observationCancellables)
            }
            if connectionHealth != nil {
                connectionHealth = nil
            }
            subscribeToRoamProtocolNotifications()
            recomputeRoamProtocol()
            return
        }
        // tmux/herdr window titles come only from their controller, or pane OSC
        // titles would stomp a renamed window. (id=tmux-window-title-single-writer)
        if !preserveExistingTitle,
           !isTmuxWindow,
           !isHerdrWindow,
           rexWindowLabel == nil,
           herdrCoreTabName == nil,
           let resolved = Self.resolveTitle(rawTitle: focusedTerminal.state.title, on: focusedTerminal),
           title != resolved {
            title = resolved
        }

        if connectionHealth != focusedTerminal.state.connectionHealth {
            connectionHealth = focusedTerminal.state.connectionHealth
        }

        observedTerminal = focusedTerminal
        observedTerminalHasReceivedRealTitle = !preserveExistingTitle

        armTerminalTitleObservation(terminal: focusedTerminal)
        armTerminalHealthObservation(terminal: focusedTerminal)

        subscribeToRoamProtocolNotifications()

        recomputeRoamProtocol()
    }

    private func armTerminalTitleObservation(terminal: Ghostty.TerminalView) {
        guard observedTerminal === terminal else { return }
        let terminalState = terminal.state
        guard armedTitleObservations.tryArm(terminalState) else { return }
        withObservationTracking {
            _ = terminalState.title
        } onChange: { [weak self, weak terminal, weak terminalState] in
            Task { @MainActor [weak self, weak terminal, weak terminalState] in
                if let terminalState {
                    self?.armedTitleObservations.disarm(terminalState)
                }
                guard let self, let terminal, self.observedTerminal === terminal else { return }
                let newTitle = terminal.state.title
                // (id=tmux-window-title-single-writer)
                if !self.isTmuxWindow && !self.isHerdrWindow && self.rexWindowLabel == nil
                    && self.herdrCoreTabName == nil {
                    if !self.observedTerminalHasReceivedRealTitle {
                        if !Self.shouldUseFallbackTitle(newTitle) {
                            self.observedTerminalHasReceivedRealTitle = true
                            if let resolved = Self.resolveTitle(rawTitle: newTitle, on: terminal) {
                                self.applyResolvedTitle(resolved)
                            }
                        }
                    } else if let resolved = Self.resolveTitle(rawTitle: newTitle, on: terminal) {
                        self.applyResolvedTitle(resolved)
                    }
                }
                self.armTerminalTitleObservation(terminal: terminal)
            }
        }
    }

    private func armTerminalHealthObservation(terminal: Ghostty.TerminalView) {
        guard observedTerminal === terminal else { return }
        let terminalState = terminal.state
        guard armedHealthObservations.tryArm(terminalState) else { return }
        withObservationTracking {
            _ = terminalState.connectionHealth
        } onChange: { [weak self, weak terminal, weak terminalState] in
            Task { @MainActor [weak self, weak terminal, weak terminalState] in
                if let terminalState {
                    self?.armedHealthObservations.disarm(terminalState)
                }
                guard let self, let terminal, self.observedTerminal === terminal else { return }
                let health = terminal.state.connectionHealth
                if self.connectionHealth != health {
                    self.connectionHealth = health
                }
                self.armTerminalHealthObservation(terminal: terminal)
            }
        }
    }

    func stopObserving() {
        observationCancellables.removeAll()
        observedTerminal = nil
        cancelPendingTitlePublication()
    }

    /// Deferred during a tab-switch animation so title churn can't starve the
    /// spring; throttled otherwise.
    func applyResolvedTitle(_ resolved: String) {
        // Empty means "no update": the Zig snapshot sends "" for invalid titles.
        guard !resolved.isEmpty else { return }
        if tabsModel?.isTabSwitchAnimating == true {
            deferredTitle = resolved
            return
        }
        deferredTitle = nil
        scheduleTitlePublication(resolved)
    }

    func flushDeferredTitle() {
        guard let pending = deferredTitle else { return }
        deferredTitle = nil
        scheduleTitlePublication(pending)
    }

    private func subscribeToScrollActivityNotifications() {
        NotificationCenter.default.publisher(for: TerminalScrollActivity.didChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !TerminalScrollActivity.isActive else { return }
                self.titleThrottle.noteScrollingEnded()
                if self.titleThrottle.hasPendingValue {
                    self.publishPendingTitle()
                }
            }
            .store(in: &observationCancellables)
    }

    var hasBackgroundDeferredTitle: Bool {
        titleThrottle.hasPendingValue
    }

    func replayBackgroundDeferredTitleIfNeeded() {
        guard !Ghostty.isAppBackgroundedAtomic, titleThrottle.hasPendingValue else { return }
        publishPendingTitle()
    }

    private func scheduleTitlePublication(_ resolved: String) {
        if Ghostty.isAppBackgroundedAtomic {
            titlePublicationTimer?.invalidate()
            titlePublicationTimer = nil
            titleThrottle.holdForBackground(resolved, currentPublished: title)
            return
        }
        let decision = titleThrottle.submit(
            resolved,
            currentPublished: title,
            now: ProcessInfo.processInfo.systemUptime,
            isScrolling: TerminalScrollActivity.isActive
        )
        applyTitlePublicationDecision(decision)
    }

    private func publishPendingTitle() {
        if Ghostty.isAppBackgroundedAtomic {
            titlePublicationTimer?.invalidate()
            titlePublicationTimer = nil
            return
        }
        if tabsModel?.isTabSwitchAnimating == true {
            titlePublicationTimer?.invalidate()
            titlePublicationTimer = nil
            if deferredTitle == nil, let pending = titleThrottle.pendingValue {
                deferredTitle = pending
            }
            return
        }
        let decision = titleThrottle.pollDue(
            currentPublished: title,
            now: ProcessInfo.processInfo.systemUptime,
            isScrolling: TerminalScrollActivity.isActive
        )
        applyTitlePublicationDecision(decision)
    }

    private func applyTitlePublicationDecision(_ decision: TerminalTitlePublicationThrottle.Decision) {
        switch decision {
        case .noop:
            if !titleThrottle.hasPendingValue {
                titlePublicationTimer?.invalidate()
                titlePublicationTimer = nil
            }
        case .publishNow(let next):
            titlePublicationTimer?.invalidate()
            titlePublicationTimer = nil
            let signpost = TmuxPipelineSignposts.begin("tab.title.publish")
            defer { TmuxPipelineSignposts.end("tab.title.publish", signpost) }
            if title != next { title = next }
        case .scheduleAfter(let delay):
            titlePublicationTimer?.invalidate()
            let timer = Timer(
                timeInterval: max(0.005, delay),
                repeats: false
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.titlePublicationTimer = nil
                    self.publishPendingTitle()
                }
            }
            titlePublicationTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// So a stale timer can't overwrite the new pane's initial title.
    private func cancelPendingTitlePublication() {
        titlePublicationTimer?.invalidate()
        titlePublicationTimer = nil
        titleThrottle.reset()
        deferredTitle = nil
    }

    func recomputeRoamProtocol() {
        let computed = Self.computeRoamProtocol(in: splitTree)
        if activeRoamProtocol != computed {
            activeRoamProtocol = computed
        }
    }

    // MARK: - Title resolution

    /// Nil means keep the existing title (local shells with a fallback title).
    static func resolveTitle(rawTitle: String, on terminal: Ghostty.TerminalView) -> String? {
        if !shouldUseFallbackTitle(rawTitle) {
            return terminal.isHerdrCorePane ? HerdrCore.shortTitle(rawTitle) : rawTitle
        }
        switch terminal.connectionConfig {
        case .ssh(let config): return config.displayName
        case .mosh(let config): return config.sshConfig.displayName
        case .trzsz(let config): return config.sshConfig.displayName
        case .kubernetes(let config): return config.displayName
        case .console(let config): return config.displayName
        case .ec2Console(let config): return config.displayName
        case .local: return nil  // preserve existing
        case .shellLaunchedSSH(let sshConfig, _): return sshConfig.displayName
        case .shellLaunchedMosh(let moshConfig, _): return moshConfig.sshConfig.displayName
        case .shellLaunchedTrzsz(let trzszConfig, _): return trzszConfig.sshConfig.displayName
        case .trzszTransfer(_, let displayName, _): return displayName
        // Unreachable for terminals; kept for exhaustiveness.
        case .vnc(let config): return config.displayName
        case .kvm(let config): return config.displayName
        case .browser(let config): return config.displayName
        }
    }

    static func shouldUseFallbackTitle(_ title: String) -> Bool {
        return title.isEmpty || title == "ghostty"
    }

    static func computeRoamProtocol(in splitTree: SplitTree<SplitPaneView>) -> MainView.RoamProtocol {
        for terminal in splitTree.terminalLeaves {
            if let moshSession = terminal.session as? MoshSession, moshSession.isRunning {
                return .mosh
            }
            if let trzszSession = terminal.session as? TrzszSession, trzszSession.isRunning {
                return .trzsz
            }
            #if !targetEnvironment(macCatalyst)
            if let localSession = terminal.session as? LocalShellSession {
                if localSession.embeddedMoshSession != nil {
                    return .mosh
                }
                if localSession.embeddedTrzszSession != nil {
                    return .trzsz
                }
            }
            #endif
        }
        return .none
    }

    func setFallbackTitle(_ newTitle: String) {
        if title != newTitle {
            title = newTitle
        }
    }

    func retargetWindow(to newWindowId: String, isWindowFocused: Bool) {
        guard windowId != newWindowId else { return }
        windowId = newWindowId
        for terminal in splitTree {
            terminal.retargetWindow(to: newWindowId)
            terminal.setWindowActive(isWindowFocused)
            terminal.containingTabID = id
        }
        markGroupingInputsChanged()
    }
}

// MARK: - TabsModel

/// A window's tabs plus selection and drag state.
@MainActor
@Observable
final class TabsModel {
    @ObservationIgnored weak var tabCloseEffectStage: TabCloseEffectStage?
    /// The session restore animation is on screen and stands in for a spinner.
    var showsRestoreAnimation = false
    @ObservationIgnored private(set) var selectionRevision: UInt64 = 0
    /// Local pane choices only. A server replacing the focused leaf as
    /// part of a move must not cancel following that move.
    @ObservationIgnored var userPaneFocusRevision: UInt64 = 0
    /// One projected destination per window. Its gateway occupies the
    /// selection until the first snapshot or a newer local selection.
    enum PendingProjection {
        case herdr(SerializableHerdrSelection)
        case core(SerializableHerdrCoreSelection)
        case rex(UUID, windowID: String)

        var owner: UUID {
            switch self {
            case .herdr(let target): target.gatewayTerminalUUID
            case .core(let target): target.gatewayTerminalUUID
            case .rex(let owner, _): owner
            }
        }
    }

    var pendingProjection: PendingProjection? {
        didSet {
            if oldValue?.owner != pendingProjection?.owner {
                revealedProjectionOwner = nil
            }
        }
    }

    /// Visibility and navigation have separate lifetimes. An authentication
    /// prompt, retry or deadline can expose the gateway while its destination
    /// still needs to survive an autosave and the next successful snapshot.
    @ObservationIgnored private var revealedProjectionOwner: UUID?
    @ObservationIgnored var cancelledHerdrRestoreOwner: UUID?
    @ObservationIgnored private var gatewayRevealTask: Task<Void, Never>?
    @ObservationIgnored private var heldGatewayViews: [Ghostty.TerminalView] = []

    private func releaseGatewayKeyboard(restoreFocus: Bool) {
        guard !heldGatewayViews.isEmpty else { return }
        for view in heldGatewayViews {
            view.setWaitingForGatewayReveal(false, restoreFocus: restoreFocus)
        }
        heldGatewayViews.removeAll()
    }

    var pendingHerdrSelection: SerializableHerdrSelection? {
        guard case .herdr(let target) = pendingProjection else { return nil }
        return target
    }

    func pendingRexWindow(for gateway: UUID) -> String? {
        guard case .rex(let owner, let windowID) = pendingProjection, owner == gateway else { return nil }
        return windowID
    }

    /// A carrying shell is ready, so a missing controller now means
    /// auto-attach was suppressed, unsupported or could not start.
    func gatewayStartupCompleted(owner: UUID) {
        if HerdrController.controller(forGateway: owner) == nil {
            finishHerdrRestore(owner: owner)
        }
        guard let target = pendingProjection, target.owner == owner else { return }
        switch target {
        case .core where HerdrCoreController.controller(forGateway: owner) == nil,
             .rex where RexController.controller(forGateway: owner) == nil:
            finishProjectionRestore(owner: owner)
        default: break
        }
    }

    func revealRestoringGateway(owner: UUID) {
        guard pendingProjection?.owner == owner, revealedProjectionOwner != owner else { return }
        revealedProjectionOwner = owner
        syncDisplayedTab()
    }

    func userDidInteractWithGateway(tabID: UUID?) {
        guard let tabID, selectedTabID == tabID, displayedTabID == tabID,
              let target = pendingProjection, target.owner == revealedProjectionOwner else { return }
        cancelledHerdrRestoreOwner = pendingHerdrSelection?.gatewayTerminalUUID
        pendingProjection = nil
    }

    func finishHerdrRestore(owner: UUID) {
        // Cancellation already cleared the destination. Its one-shot focus
        // decision must not survive a failed or stopped attachment.
        if cancelledHerdrRestoreOwner == owner { cancelledHerdrRestoreOwner = nil }
        if pendingHerdrSelection?.gatewayTerminalUUID == owner { finishProjectionRestore(owner: owner) }
    }

    func finishProjectionRestore(owner: UUID) {
        guard pendingProjection?.owner == owner else { return }
        pendingProjection = nil
        syncDisplayedTab()
    }

    var tabs: [TabModel] = [] {
        didSet {
            indexByIDCache = nil
            groupingInputsRevision &+= 1
            invalidateGroupingCache()
            let currentSelectedID = selectedTabID
            let currentDisplayedID = displayedTabID
            for tab in tabs {
                tab.tabsModel = self
                let shouldSelect = tab.id == currentSelectedID
                if tab.isSelectedInWindow != shouldSelect {
                    tab.isSelectedInWindow = shouldSelect
                }
                let shouldDisplay = tab.id == currentDisplayedID
                if tab.isDisplayedInWindow != shouldDisplay {
                    tab.isDisplayedInWindow = shouldDisplay
                }
            }
            let liveIDs = Set(tabs.map(\.id))
            layout.absorb(live: slots)
            if !tabs.isEmpty { isAwaitingServer = false }
            primaryProjectAssignments = primaryProjectAssignments.filter { liveIDs.contains($0.key) }
            selectionHistory.removeAll { !liveIDs.contains($0) }
            pruneWarmTabs(keeping: liveIDs)
            scheduleSelectedGroupRefresh()
            AgentAttentionCenter.shared.topologyDidChange()
        }
    }

    // MARK: - Layout

    /// The order of this window's tabs, with places held for server tabs that
    /// are away.
    @ObservationIgnored var layout = TabLayout()
    /// An empty window whose tabs all come from a server that is not attached.
    var awaitsServerTabs: Bool { isAwaitingServer && tabs.isEmpty && !layout.remoteKeys.isEmpty }
    private var isAwaitingServer = false
    /// The server tab to select once it is back, unless the user picks first.
    @ObservationIgnored private(set) var awaitedSelection: (key: RemoteTabKey, revision: UInt64)?

    var slots: [TabSlot] { tabs.map(\.slot) }

    func restoreLayout(_ saved: TabLayout) {
        layout = saved
        layout.absorb(live: slots)
        awaitServerTabs()
        awaitSelection(saved.selected)
    }

    func awaitServerTabs() { isAwaitingServer = tabs.isEmpty }

    func awaitSelection(_ key: RemoteTabKey?) {
        awaitedSelection = key.map { ($0, selectionRevision) }
    }

    var validAwaitedSelection: RemoteTabKey? {
        awaitedSelection.flatMap { $0.revision == selectionRevision ? $0.key : nil }
    }

    /// Names the tab still awaited, not the stand-in shown meanwhile.
    var layoutForPersistence: TabLayout {
        var saved = layout
        saved.selected = validAwaitedSelection ?? layout.selected
        return saved
    }

    /// Selects a returning tab if it was in front, or if nothing is.
    func selectAwaited(_ tab: TabModel) {
        let awaited = validAwaitedSelection
        guard selectedTabID == nil || awaited != nil && awaited == tab.placementKey else { return }
        select(tab, stillAwaiting: awaited)
    }

    /// A selection the user did not make, so the awaited tab is still due.
    func select(_ tab: TabModel, stillAwaiting awaited: RemoteTabKey?) {
        tab.selectInWindow()
        awaitSelection(awaited == tab.placementKey ? nil : awaited)
    }

    /// Stored mirror of the selected tab's effective group, kept in sync with
    /// both `selectedTabID` and `groupingInputsRevision`. Reading `selectedGroupID`
    /// hits this fast path during tab switches so sidebar gateway headers only
    /// invalidate when the selected tab actually crosses groups or grouping
    /// inputs change (overrides, async tmux/herdr classification).
    private var cachedSelectedGroupID: TabGroupID?
    @ObservationIgnored private var selectedGroupCacheRevision: GroupingRevision?
    @ObservationIgnored private var selectedGroupRefreshScheduled = false

    var selectedGroupID: TabGroupID? {
        let currentGrouping = currentGroupingRevision
        if selectedGroupCacheRevision == currentGrouping {
            return cachedSelectedGroupID
        }
        return effectiveGroupID(for: selectedTab)
    }

    /// Nil only when `tabs` is empty. Every selection change funnels through here.
    var selectedTabID: UUID? {
        didSet {
            guard oldValue != selectedTabID else { return }
            if let selectedTabID {
                selectionHistory.removeAll { $0 == selectedTabID }
                selectionHistory.append(selectedTabID)
            }
            selectionRevision &+= 1
            // Kept while nothing is selected: its server may be back.
            if let selectedTab { layout.selected = selectedTab.placementKey }
            releaseGatewayKeyboard(restoreFocus: false)
            gatewayRevealTask?.cancel()
            gatewayRevealTask = nil
            if let owner = pendingProjection?.owner,
               selectedTab?.splitTree.contains(where: { $0.uuid == owner }) != true {
                cancelledHerdrRestoreOwner = pendingHerdrSelection?.gatewayTerminalUUID
                pendingProjection = nil
            }
            if let oldValue, let oldTab = tab(withID: oldValue), oldTab.isSelectedInWindow {
                oldTab.isSelectedInWindow = false
            }
            if let newValue = selectedTabID, let newTab = tab(withID: newValue), !newTab.isSelectedInWindow {
                newTab.isSelectedInWindow = true
            }
            if let oldValue {
                recordWarmTab(oldValue)
            }
            if let newValue = selectedTabID {
                removeWarmTabTracking(newValue)
            }
            beginTabSwitchAnimationGate()
            let currentTab = selectedTab
            let newGroup = refreshSelectedGroupID(for: currentTab)
            if let tab = currentTab { rememberSelectionScope(of: tab) }
            if isGroupedModeEnabled, !isProjectGroupingActive,
               let selectedGroup = newGroup,
               activeGroupID != selectedGroup {
                activeGroupID = selectedGroup
            }
            syncDisplayedTab()
            if !isRapidTabSwitching {
                AgentAttentionCenter.shared.visibilityDidChange()
                HerdrController.selectedTabDidChange(in: self)
                HerdrCoreController.selectedTabDidChange(in: self)
                RexController.selectedTabDidChange(in: self)
            }
        }
    }

    // Oldest first. Unlike warm tabs, visits survive long sessions and include non-terminal panes.
    @ObservationIgnored private var selectionHistory: [UUID] = []
    @ObservationIgnored private var lastSelectedTabByScope: [ScopeKey: UUID] = [:]

    /// Lags `selectedTabID` until the target's terminals present a first frame,
    /// so a swap never shows the empty translucent layer. Focus doesn't lag.
    var displayedTabID: UUID? {
        didSet {
            guard oldValue != displayedTabID else { return }
            if displayedTabID == selectedTabID {
                if let owner = pendingProjection?.owner {
                    revealedProjectionOwner = owner
                    for view in selectedTab?.splitTree.terminalLeaves ?? [] {
                        view.revealedGatewayModel = self
                    }
                }
                releaseGatewayKeyboard(restoreFocus: true)
            }
            if let oldValue, let oldTab = tab(withID: oldValue), oldTab.isDisplayedInWindow {
                oldTab.isDisplayedInWindow = false
            }
            if let newValue = displayedTabID, let newTab = tab(withID: newValue), !newTab.isDisplayedInWindow {
                newTab.isDisplayedInWindow = true
            }
        }
    }

    /// Runtime-only, so restoration always lands non-full-screen.
    var fullScreenPaneID: UUID?

    /// Invalidates in-flight reveal waiters when selection changes again.
    @ObservationIgnored private var displayRevealGeneration = 0

    /// Closes held by holdClose(of:untilDrawn:close:), keyed by closing tab;
    /// true while the held close runs.
    @ObservationIgnored private var heldCloses: [UUID: Bool] = [:]

    /// Title writers defer while this is up so churn can't starve the selection
    /// spring. Ignored by Observation so flipping it invalidates nothing.
    @ObservationIgnored private(set) var isTabSwitchAnimating = false
    @ObservationIgnored private var tabSwitchAnimationTimer: Timer?

    var draggingTabID: UUID?

    /// Set by the sidebar. With grouped mode also on, the top bar and keyboard
    /// navigation scope to the selected tab's project. (id=agent-project)
    var projectScopedInboxEnabled: Bool = AgentAttentionSettings.projectGroupingSelected {
        didSet {
            guard oldValue != projectScopedInboxEnabled else { return }
            invalidateNavigationCache()
            // Keep the selected tab visible by activating its group.
            if !projectScopedInboxEnabled, isGroupedModeEnabled,
               let selectedGroup = effectiveGroupID(for: selectedTab) {
                activeGroupID = selectedGroup
            }
        }
    }

    var isGroupedModeEnabled: Bool = false {
        didSet {
            guard oldValue != isGroupedModeEnabled else { return }
            invalidateNavigationCache()
            // The selected tab's group wins over a stale persisted one.
            if isGroupedModeEnabled, let selectedGroup = effectiveGroupID(for: selectedTab) {
                activeGroupID = selectedGroup
            }
            normalizeGroupingSelection()
        }
    }

    var activeGroupID: TabGroupID? {
        didSet {
            guard oldValue != activeGroupID else { return }
            invalidateNavigationCache()
            normalizeGroupingSelection()
        }
    }

    /// Stale ids are ignored by effective grouping.
    var tabGroupOverrides: [UUID: TabGroupID] = [:] {
        didSet {
            groupingInputsRevision &+= 1
            invalidateGroupingCache()
            scheduleSelectedGroupRefresh()
        }
    }

    /// Bumped whenever a grouping input changes: the tab list, the overrides,
    /// or any member tab's `groupingRevision`. One observed counter instead of
    /// reading every tab's revision, which made each grouping lookup O(n).
    private(set) var groupingInputsRevision: UInt64 = 0

    func tabGroupingInputsDidChange() {
        groupingInputsRevision &+= 1
        scheduleSelectedGroupRefresh()
    }

    @discardableResult
    private func refreshSelectedGroupID(for tab: TabModel? = nil) -> TabGroupID? {
        let target = tab ?? selectedTab
        let resolved = effectiveGroupID(for: target)
        selectedGroupCacheRevision = currentGroupingRevision
        if cachedSelectedGroupID != resolved {
            cachedSelectedGroupID = resolved
        }
        return resolved
    }

    /// Coalesces grouping-input bursts (e.g. tmux/herdr attach classifying
    /// many tabs at once) into one cache update so `selectedGroupID` returns to
    /// its O(1) non-`selectedTabID`-observing fast path.
    private func scheduleSelectedGroupRefresh() {
        guard !selectedGroupRefreshScheduled else { return }
        selectedGroupRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.selectedGroupRefreshScheduled = false
            RexController.updateGatewayTabVisibility(in: self)
            let resolved = self.refreshSelectedGroupID()
            if let tab = self.selectedTab {
                self.rememberSelectionScope(of: tab)
            }
            if self.isGroupedModeEnabled, !self.isProjectGroupingActive,
               let resolved,
               self.activeGroupID != resolved {
                self.activeGroupID = resolved
            }
        }
    }

    /// Unknown ids are kept so late-classified groups recover their position.
    var sidebarGroupOrder: [String] = []

    /// Grouped-mode moves write here instead of `tabs`, so toggling is lossless.
    var sidebarGroupTabOrders: [String: [UUID]] = [:] {
        didSet {
            guard oldValue != sidebarGroupTabOrders else { return }
            // Even a cached grouping read must observe a reorder.
            groupingInputsRevision &+= 1
            invalidateGroupingCache()
        }
    }

    /// Stale ids are kept so asynchronously resolved projects recover their position.
    var projectGroupOrder: [ProjectGroupID] = [] {
        didSet {
            guard oldValue != projectGroupOrder else { return }
            orderRevision &+= 1
            invalidateNavigationCache()
        }
    }

    var projectTabOrders: [ProjectGroupID: [UUID]] = [:] {
        didSet {
            guard oldValue != projectTabOrders else { return }
            orderRevision &+= 1
            invalidateNavigationCache()
        }
    }

    var draggingProjectGroupID: ProjectGroupID?

    /// Sticky while present, so focus changes don't move a split tab between sections.
    @ObservationIgnored private var primaryProjectAssignments: [UUID: ProjectGroupID] = [:]
    private var orderRevision: UInt64 = 0

    @ObservationIgnored private var groupingCache: GroupingSnapshot?
    @ObservationIgnored private var navigationCache: NavigationSnapshot?
    @ObservationIgnored private var orderedGroupsCache: (revision: GroupingRevision, order: [String], groups: [TabGroup])?
    @ObservationIgnored private var hasAnyProjectCache: (grouping: GroupingRevision, projectClock: UInt64, value: Bool)?

    // MARK: - Warm LRU Occlusion Grace Cache

    /// Recently visited non-selected terminal tabs kept briefly un-occluded so
    /// switching back/forth or reversing direction reveals in 1 frame with zero
    /// Metal cold-redraw or CADisplayLink polling.
    @ObservationIgnored private static let maxWarmBackgroundTabs = 2
    @ObservationIgnored private static let warmTabGraceInterval: CFTimeInterval = 4.0
    @ObservationIgnored private var warmTabOrder: [UUID] = []
    @ObservationIgnored private var warmTabExpirations: [UUID: CFTimeInterval] = [:]
    @ObservationIgnored private var warmEvictionTimer: Timer?
    @ObservationIgnored var onWarmTabEvicted: ((UUID) -> Void)?

    // MARK: - Rapid Key-Repeat Tab Scrubbing

    /// True while the user is holding down Cmd+Shift+[ / ] (or rapidly stepping
    /// through 3+ tabs). Tab-bar and sidebar highlights stay live, while heavy
    /// landing-only work (first responder, Ghostty focus, tmux/herdr select,
    /// cold Metal wakes, AgentAttention sweeps) defers until settle.
    @ObservationIgnored private(set) var isRapidTabSwitching = false
    @ObservationIgnored private var lastKeyboardTabSwitchTime: CFTimeInterval = 0
    @ObservationIgnored private var consecutiveRapidSwitches = 0
    @ObservationIgnored private var rapidSwitchSettleTimer: Timer?
    @ObservationIgnored private(set) var rapidSwitchOriginTabID: UUID?
    @ObservationIgnored var onRapidTabSwitchSettled: ((UUID?, UUID?) -> Void)?

    deinit {
        tabSwitchAnimationTimer?.invalidate()
        warmEvictionTimer?.invalidate()
        rapidSwitchSettleTimer?.invalidate()
    }

    private struct GroupingRevision: Equatable {
        let inputs: UInt64
        let profiles: UInt64
    }

    private struct GroupingSnapshot {
        let revision: GroupingRevision
        let visibleTabs: [TabModel]
        let effectiveIDs: [UUID: TabGroupID]
        let groupOrder: [TabGroupID]
        let groupTabIDs: [TabGroupID: [UUID]]
        /// Position in `visibleTabs`.
        let visibleIndexByID: [UUID: Int]
        /// Position among the non-hidden members of the tab's own group.
        let groupPositionByID: [UUID: Int]
        /// Ordered gateway owner IDs shared by both top `TabBar` and `VerticalTabSidebar`.
        let gatewayOwnerIDs: [UUID]
        let availableGroups: [TabGroup]
    }

    private struct NavigationRevision: Equatable {
        let groupingRevision: GroupingRevision
        let isGroupedModeEnabled: Bool
        let activeGroupID: TabGroupID?
        let selectedFallbackID: UUID?
        let projectScopedInbox: Bool
        let projectClockRevision: UInt64
        let orderRevision: UInt64
    }

    private struct NavigationSnapshot {
        let revision: NavigationRevision
        let tabs: [TabModel]
        let indexByID: [UUID: Int]
        let projection: TabOrderProjection
    }

    /// Seeds the gate for terminals created while an overlay is open, which
    /// would otherwise steal first responder from it.
    @ObservationIgnored var overlayOwnsKeyboard = false

    /// Cleared by the tab bar once it has scrolled.
    var pendingScrollToTabID: UUID?

    init() {}

    private func invalidateGroupingCache() {
        groupingCache = nil
        navigationCache = nil
        orderedGroupsCache = nil
        hasAnyProjectCache = nil
    }

    private func invalidateNavigationCache() {
        navigationCache = nil
    }

    // MARK: - Warm Tab LRU Helpers

    var warmTabIDs: Set<UUID> {
        Set(warmTabOrder)
    }

    func isWarmTab(_ id: UUID) -> Bool {
        warmTabExpirations[id] != nil
    }

    private func recordWarmTab(_ id: UUID) {
        guard let tab = tab(withID: id),
              !tab.splitTree.isEmpty,
              tab.splitTree.allSatisfy({ $0.asTerminal != nil }) else {
            return
        }
        // Only keep tabs that have actually rendered a frame warm; an unrendered
        // tab passed through during scrubbing shouldn't occupy a warm slot.
        guard tab.splitTree.shownTerminalLeaves.allSatisfy({ $0.hasRenderedFirstFrame }) else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        warmTabOrder.removeAll { $0 == id }
        warmTabOrder.insert(id, at: 0)
        warmTabExpirations[id] = now + Self.warmTabGraceInterval

        while warmTabOrder.count > Self.maxWarmBackgroundTabs {
            let evicted = warmTabOrder.removeLast()
            warmTabExpirations.removeValue(forKey: evicted)
            onWarmTabEvicted?(evicted)
        }
        rescheduleWarmEvictionTimer(now: now)
    }

    private func removeWarmTabTracking(_ id: UUID) {
        guard warmTabExpirations.removeValue(forKey: id) != nil else { return }
        warmTabOrder.removeAll { $0 == id }
        rescheduleWarmEvictionTimer(now: ProcessInfo.processInfo.systemUptime)
    }

    private func pruneWarmTabs(keeping liveIDs: Set<UUID>) {
        guard !warmTabOrder.isEmpty else { return }
        warmTabOrder.removeAll { !liveIDs.contains($0) }
        warmTabExpirations = warmTabExpirations.filter { liveIDs.contains($0.key) }
        rescheduleWarmEvictionTimer(now: ProcessInfo.processInfo.systemUptime)
    }

    func clearWarmTabs(occludeEvicted: Bool = false) {
        warmEvictionTimer?.invalidate()
        warmEvictionTimer = nil
        let evicted = warmTabOrder
        warmTabOrder.removeAll()
        warmTabExpirations.removeAll()
        if occludeEvicted {
            for id in evicted {
                onWarmTabEvicted?(id)
            }
        }
    }

    private func rescheduleWarmEvictionTimer(now: TimeInterval) {
        warmEvictionTimer?.invalidate()
        warmEvictionTimer = nil
        guard let nextDeadline = warmTabExpirations.values.min() else { return }
        let delay = max(0.05, nextDeadline - now)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.evictExpiredWarmTabs()
            }
        }
        warmEvictionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func evictExpiredWarmTabs() {
        let now = ProcessInfo.processInfo.systemUptime
        var expired: [UUID] = []
        for id in warmTabOrder {
            if let deadline = warmTabExpirations[id], deadline <= now + 0.02 {
                expired.append(id)
            }
        }
        for id in expired {
            warmTabExpirations.removeValue(forKey: id)
            warmTabOrder.removeAll { $0 == id }
            onWarmTabEvicted?(id)
        }
        rescheduleWarmEvictionTimer(now: now)
    }

    // MARK: - Rapid Key-Repeat Scrubbing Helpers

    /// Records a keyboard-driven sequential tab switch (`Cmd+Shift-[` / `]`).
    /// Returns `true` when rapid key-repeat scrubbing is active (3rd+ rapid step
    /// within 140ms), signaling callers to defer heavy landing-only work until
    /// `flushRapidTabSwitchIfNeeded()` runs after a 75ms settle window.
    func noteKeyboardTabSwitch(from oldID: UUID?) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - lastKeyboardTabSwitchTime
        lastKeyboardTabSwitchTime = now

        if dt < 0.14 {
            consecutiveRapidSwitches += 1
        } else {
            consecutiveRapidSwitches = 0
        }

        if consecutiveRapidSwitches >= 2 {
            if !isRapidTabSwitching {
                isRapidTabSwitching = true
                rapidSwitchOriginTabID = oldID
            }
            scheduleRapidSwitchSettleTimer()
            return true
        }
        return false
    }

    /// Immediately commits any pending deferred rapid-scrubbing activation.
    /// Call before non-scrubbing selections (clicks, Cmd+1..9), tab closes, or
    /// user keystrokes so focus/input never lands on a stale tab.
    func flushRapidTabSwitchIfNeeded() {
        rapidSwitchSettleTimer?.invalidate()
        rapidSwitchSettleTimer = nil
        consecutiveRapidSwitches = 0
        guard isRapidTabSwitching else { return }
        isRapidTabSwitching = false
        let origin = rapidSwitchOriginTabID
        rapidSwitchOriginTabID = nil
        syncDisplayedTab()
        AgentAttentionCenter.shared.visibilityDidChange()
        HerdrController.selectedTabDidChange(in: self)
        HerdrCoreController.selectedTabDidChange(in: self)
        RexController.selectedTabDidChange(in: self)
        onRapidTabSwitchSettled?(origin, selectedTabID)
    }

    private func scheduleRapidSwitchSettleTimer() {
        rapidSwitchSettleTimer?.invalidate()
        let timer = Timer(timeInterval: 0.075, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushRapidTabSwitchIfNeeded()
            }
        }
        rapidSwitchSettleTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private var currentGroupingRevision: GroupingRevision {
        GroupingRevision(
            inputs: groupingInputsRevision,
            profiles: ConnectionProfileChangeClock.shared.revision
        )
    }

    private func groupingSnapshot() -> GroupingSnapshot {
        let revision = currentGroupingRevision
        if let groupingCache, groupingCache.revision == revision {
            return groupingCache
        }

        // A hidden gateway still heads its family, tmux or herdr.
        let groupableTabs = tabs.filter {
            !$0.isHiddenTmuxWindow || $0.isTmuxGateway || $0.isTmuxWindow || $0.isHerdrGateway || $0.isHerdrWindow
        }
        let visibleTabs = tabs.filter { !$0.isHiddenTmuxWindow }
        let autoIDs = autoGroupIDs(for: groupableTabs)
        let validIDs = Set(autoIDs.values)
        var effectiveIDs: [UUID: TabGroupID] = [:]
        var buckets: [TabGroupID: [UUID]] = [:]
        var order: [TabGroupID] = []

        // Insert gateways after collecting the window groups. A gateway moving
        // between sessions must not change the order of the sessions themselves.
        var rexGateways: [(group: TabGroupID, tabID: UUID)] = []
        for tab in groupableTabs {
            let auto = autoIDs[tab.id] ?? .other(String(localized: "Other", comment: "Tab group title for uncategorized terminals"))
            let override = tabGroupOverrides[tab.id].flatMap { validIDs.contains($0) ? $0 : nil }
            // Suspend a carrying shell's custom group until it disconnects.
            let id = auto.kind == .rex && !tab.isRexWindow ? auto : (override ?? auto)
            effectiveIDs[tab.id] = id
            if tab.rexGatewayUUID != nil, !tab.isRexWindow, tab.rexGatewayGroupSessionID != nil {
                rexGateways.append((id, tab.id))
                continue
            }
            if buckets[id] == nil { order.append(id) }
            buckets[id, default: []].append(tab.id)
        }
        for (id, gateway) in rexGateways {
            if buckets[id] == nil { order.append(id) }
            // Keep ⌘1 on the gateway even if its shell moved in flat mode.
            buckets[id, default: []].insert(gateway, at: 0)
        }
        let byID = Dictionary(uniqueKeysWithValues: groupableTabs.map { ($0.id, $0) })
        for (groupID, tabIDs) in buckets {
            // A Rex session's order is its server's, which `tabs` follows.
            var ordered = groupID.kind == .rex ? tabIDs : TabOrderRules.applyingPreferredOrder(
                sidebarGroupTabOrders[groupID.rawValue] ?? [],
                to: tabIDs
            )
            if groupID.kind == .herdr {
                ordered = Self.groupedByHerdrWorkspace(ordered, byID: byID)
            }
            buckets[groupID] = ordered
        }
        var groupPositionByID: [UUID: Int] = [:]
        for tabIDs in buckets.values {
            var position = 0
            for id in tabIDs {
                guard let tab = byID[id], !tab.isHiddenTmuxWindow else { continue }
                if groupPositionByID[id] == nil { groupPositionByID[id] = position }
                position += 1
            }
        }

        let allByID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        let resolvedGroups: [TabGroup] = order.compactMap { id in
            guard let tabIDs = buckets[id], !tabIDs.isEmpty else { return nil }
            return TabGroup(id: id, title: groupTitle(for: id, tabIDs: tabIDs, byID: allByID), tabIDs: tabIDs)
        }
        let gatewayOwnerIDs = TmuxTabBadgeResolver.activeGatewayOwnerIDs(in: tabs)

        let snapshot = GroupingSnapshot(
            revision: revision,
            visibleTabs: visibleTabs,
            effectiveIDs: effectiveIDs,
            groupOrder: order,
            groupTabIDs: buckets,
            visibleIndexByID: Dictionary(firstWins: visibleTabs.enumerated().map { ($1.id, $0) }),
            groupPositionByID: groupPositionByID,
            gatewayOwnerIDs: gatewayOwnerIDs,
            availableGroups: resolvedGroups
        )
        groupingCache = snapshot
        return snapshot
    }

    /// Gateway first, then each workspace contiguously, matching the sidebar.
    private static func groupedByHerdrWorkspace(_ ids: [UUID], byID: [UUID: TabModel]) -> [UUID] {
        var gateway: [UUID] = []
        var workspaceOrder: [String] = []
        var byWorkspace: [String: [UUID]] = [:]
        var rest: [UUID] = []
        for id in ids {
            guard let tab = byID[id] else {
                rest.append(id)
                continue
            }
            if tab.isHerdrGateway {
                gateway.append(id)
            } else if tab.isHerdrWindow, let workspaceId = tab.herdrWorkspaceId {
                if byWorkspace[workspaceId] == nil { workspaceOrder.append(workspaceId) }
                byWorkspace[workspaceId, default: []].append(id)
            } else {
                rest.append(id)
            }
        }
        return gateway + workspaceOrder.flatMap { byWorkspace[$0] ?? [] } + rest
    }

    private func navigationSnapshot() -> NavigationSnapshot {
        let grouping = groupingSnapshot()
        // A regrouped tab can move before the deferred active-group refresh.
        // Resolve the bar and gestures from the same selected identity.
        let resolvedActiveGroupID = isGroupedModeEnabled
            ? selectedGroupID ?? activeGroupID.flatMap { grouping.groupTabIDs[$0] != nil ? $0 : nil }
            : nil
        let projectClockRevision: UInt64 = projectScopedInboxEnabled ? ProjectGroupingClock.shared.revision : 0
        let anyProject = projectScopedInboxEnabled && computeHasAnyProject(
            grouping: grouping,
            projectClockRevision: projectClockRevision
        )
        let projectGrouping = projectScopedInboxEnabled && isGroupedModeEnabled && anyProject
        let revision = NavigationRevision(
            groupingRevision: grouping.revision,
            isGroupedModeEnabled: isGroupedModeEnabled,
            activeGroupID: resolvedActiveGroupID,
            selectedFallbackID: projectGrouping ? selectedTabID : nil,
            projectScopedInbox: projectGrouping,
            projectClockRevision: projectClockRevision,
            orderRevision: orderRevision
        )
        if let navigationCache, navigationCache.revision == revision {
            return navigationCache
        }

        let byID = Dictionary(uniqueKeysWithValues: grouping.visibleTabs.map { ($0.id, $0) })
        let navigationIDs: [UUID]
        let sections: [ProjectTabSection]
        let mode: TabOrderMode
        let activeProjectID: ProjectGroupID?
        let activeScopeTitle: String?
        let allProjectSections = projectScopedInboxEnabled && anyProject
            ? buildProjectSections(visibleTabs: grouping.visibleTabs)
            : []

        if projectGrouping {
            sections = allProjectSections
            let activeSection = TabOrderRules.activeSectionIndex(
                containing: selectedTabID,
                in: sections.map(\.tabIDs)
            ).map { sections[$0] }
            navigationIDs = activeSection?.tabIDs ?? grouping.visibleTabs.map(\.id)
            mode = .projectGrouped
            activeProjectID = activeSection?.id
            activeScopeTitle = activeSection?.title
        } else if isGroupedModeEnabled {
            let groupID = resolvedActiveGroupID
            navigationIDs = groupID.flatMap { grouping.groupTabIDs[$0] }
                ?? grouping.visibleTabs.map(\.id)
            sections = allProjectSections
            mode = .userGrouped(groupID)
            activeProjectID = nil
            activeScopeTitle = groupID.flatMap { id in
                grouping.availableGroups.first(where: { $0.id == id })?.title
            }
        } else {
            navigationIDs = grouping.visibleTabs.map(\.id)
            sections = allProjectSections
            mode = .flat
            activeProjectID = nil
            activeScopeTitle = nil
        }
        let navigationTabs = navigationIDs.compactMap { byID[$0] }
        let projection = TabOrderProjection(
            mode: mode,
            navigationTabIDs: navigationTabs.map(\.id),
            projectSections: sections,
            activeProjectID: activeProjectID,
            activeScopeTitle: activeScopeTitle
        )

        let snapshot = NavigationSnapshot(
            revision: revision,
            tabs: navigationTabs,
            indexByID: Dictionary(uniqueKeysWithValues: navigationTabs.enumerated().map { entry in
                (entry.element.id, entry.offset)
            }),
            projection: projection
        )
        navigationCache = snapshot
        return snapshot
    }

    private func computeHasAnyProject(grouping: GroupingSnapshot, projectClockRevision: UInt64) -> Bool {
        if let cached = hasAnyProjectCache,
           cached.grouping == grouping.revision,
           cached.projectClock == projectClockRevision {
            return cached.value
        }
        let value = grouping.visibleTabs.contains { !projectCandidates(for: $0).isEmpty }
        hasAnyProjectCache = (grouping.revision, projectClockRevision, value)
        return value
    }

    var hasAnyProject: Bool {
        let grouping = groupingSnapshot()
        let clockRev = ProjectGroupingClock.shared.revision
        return computeHasAnyProject(grouping: grouping, projectClockRevision: clockRev)
    }

    /// Cached ordered gateway owner IDs shared by top `TabBar` and `VerticalTabSidebar`.
    var activeGatewayOwnerIDs: [UUID] {
        groupingSnapshot().gatewayOwnerIDs
    }

    private static func projectGroupID(for project: AgentProjectIdentity) -> ProjectGroupID {
        ProjectGroupID(hostKey: project.hostKey, path: project.identityPath)
    }

    private static func workspaceProjectCandidate(for tab: TabModel) -> (id: ProjectGroupID, label: String)? {
        guard tab.isHerdrWindow else { return nil }
        if let project = tab.herdrWorkspaceProject {
            return (projectGroupID(for: project), project.label)
        }
        guard let workspaceID = tab.herdrWorkspaceId,
              let ownerID = tab.owningGatewayTerminalUUID else { return nil }
        return (ProjectGroupID(hostKey: tab.herdrHostKey, path: "",
                               workspaceKey: "\(ownerID.uuidString):\(workspaceID)"),
                tab.herdrWorkspaceLabel ?? workspaceID)
    }

    private func projectCandidates(for tab: TabModel) -> [(id: ProjectGroupID, label: String)] {
        var seen = Set<ProjectGroupID>()
        let fallback = Self.workspaceProjectCandidate(for: tab)
        let candidates = tab.splitTree.compactMap { pane -> (id: ProjectGroupID, label: String)? in
            let candidate = pane.presentation.projectForGrouping.map {
                (id: Self.projectGroupID(for: $0), label: $0.label)
            } ?? fallback
            guard let candidate, seen.insert(candidate.0).inserted else { return nil }
            return candidate
        }
        return candidates.isEmpty ? fallback.map { [$0] } ?? [] : candidates
    }

    func primaryProjectGroupID(for tab: TabModel) -> ProjectGroupID {
        let candidates = projectCandidates(for: tab)
        if let assigned = primaryProjectAssignments[tab.id],
           candidates.contains(where: { $0.id == assigned }) {
            return assigned
        }
        // A standalone browser has no project directory. Keep its tabs
        // out of the unassigned terminal section when projects are active.
        let next = candidates.first?.id ?? (Self.isBrowser(tab) ? .browser : .other)
        primaryProjectAssignments[tab.id] = next
        return next
    }

    func projectGroupID(forPane paneID: UUID, in tab: TabModel) -> ProjectGroupID? {
        guard let pane = tab.splitTree.first(where: { $0.uuid == paneID }) else { return nil }
        return pane.presentation.projectForGrouping.map(Self.projectGroupID(for:))
            ?? Self.workspaceProjectCandidate(for: tab)?.id
    }

    private func buildProjectSections(visibleTabs: [TabModel]) -> [ProjectTabSection] {
        var discovered: [ProjectGroupID] = []
        var labels: [ProjectGroupID: String] = [:]
        var buckets: [ProjectGroupID: [UUID]] = [:]

        for tab in visibleTabs {
            for candidate in projectCandidates(for: tab) {
                if labels[candidate.id] == nil {
                    discovered.append(candidate.id)
                    labels[candidate.id] = candidate.label
                }
            }
            let primary = primaryProjectGroupID(for: tab)
            if primary == .browser, labels[.browser] == nil {
                discovered.append(.browser)
                labels[.browser] = TabGroupID.browser.title
            }
            if primary.isOther, labels[.other] == nil {
                discovered.append(.other)
                labels[.other] = String(localized: "Other")
            }
            buckets[primary, default: []].append(tab.id)
        }

        let known = Set(discovered)
        var orderedIDs = projectGroupOrder.filter { known.contains($0) }
        let orderedSet = Set(orderedIDs)
        let newProjects = discovered.filter { !orderedSet.contains($0) && !$0.isOther }
        let insertionIndex = orderedIDs.firstIndex(where: \.isOther) ?? orderedIDs.endIndex
        orderedIDs.insert(contentsOf: newProjects, at: insertionIndex)
        if known.contains(.other), !orderedIDs.contains(.other) {
            orderedIDs.append(.other)
        }

        let duplicateIDsByLabel = Dictionary(grouping: orderedIDs.filter(\.isProject)) {
            labels[$0] ?? String(localized: "Project")
        }

        return orderedIDs.map { id in
            let rawLabel = labels[id] ?? (id.isOther ? String(localized: "Other") : String(localized: "Project"))
            let title: String
            if id.isProject, let duplicateIDs = duplicateIDsByLabel[rawLabel],
               duplicateIDs.count > 1 {
                let sameHostIDs = duplicateIDs.filter { $0.hostKey == id.hostKey }
                let pathSuffix = TabOrderRules.shortestUniquePathSuffix(
                    for: id.path,
                    among: sameHostIDs.map(\.path)
                )
                let disambiguator: String
                if id.hostKey.isEmpty {
                    disambiguator = pathSuffix
                } else if id.workspaceKey != nil, sameHostIDs.count > 1 {
                    // Their identity keys are opaque, so number them.
                    disambiguator = "\(id.hostKey) · \((sameHostIDs.firstIndex(of: id) ?? 0) + 1)"
                } else if sameHostIDs.count > 1 {
                    disambiguator = "\(id.hostKey) · \(pathSuffix)"
                } else {
                    disambiguator = id.hostKey
                }
                title = "\(rawLabel) — \(disambiguator)"
            } else {
                title = rawLabel
            }
            let tabIDs = TabOrderRules.applyingPreferredOrder(
                projectTabOrders[id] ?? [],
                to: buckets[id] ?? []
            )
            return ProjectTabSection(id: id, title: title, tabIDs: tabIDs)
        }
    }

    func insertTab(_ tab: TabModel, at index: Int, selectIt: Bool = true) {
        let clamped = max(0, min(index, tabs.count))
        tabs.insert(tab, at: clamped)
        if selectIt {
            selectedTabID = tab.id
        }
        pendingScrollToTabID = tab.id
    }

    /// Reassigns `tabs` so Observation publishes one change, not one per mutation.
    func move(from: Int, to: Int) {
        guard from != to,
              tabs.indices.contains(from),
              to >= 0, to < tabs.count else { return }
        var copy = tabs
        let moved = copy.remove(at: from)
        copy.insert(moved, at: to)
        tabs = copy
    }

    /// `.snappy` retargets cleanly on rapid moves; a stiff spring stutters.
    func animatedMove(from: Int, to: Int) {
        withAnimation(.snappy(duration: 0.28, extraBounce: 0.0)) {
            move(from: from, to: to)
        }
    }

    /// Writes `newOrder` into `slots` only, since grouped visual neighbors aren't
    /// adjacent in `tabs`.
    func animatedPermute(slots: [Int], newOrder: [TabModel]) {
        guard slots.count == newOrder.count,
              slots.allSatisfy({ tabs.indices.contains($0) }) else { return }
        var copy = tabs
        for (slot, tab) in zip(slots, newOrder) {
            copy[slot] = tab
        }
        withAnimation(.snappy(duration: 0.28, extraBounce: 0.0)) {
            tabs = copy
        }
    }

    // MARK: - Convenience accessors

    var selectedTabIndex: Int? {
        guard let id = selectedTabID else { return nil }
        return index(of: id)
    }

    var selectedTab: TabModel? {
        guard let id = selectedTabID else { return nil }
        return tab(withID: id)
    }

    /// Initial attach may only replace its own gateway's selection. Check when the
    /// reply arrives so a background reconnect can't override a newer choice.
    func maySelectInitialMultiplexerTab(gatewayTabID: UUID?) -> Bool {
        guard let selectedTab else { return true }
        return selectedTab.id == gatewayTabID
    }

    /// Also kept while the selected gateway is still reconnecting.
    var herdrSelectionForPersistence: SerializableHerdrSelection? {
        guard let selectedTab else { return nil }
        if selectedTab.isHerdrWindow,
           let owner = selectedTab.owningGatewayTerminalUUID,
           let tabID = selectedTab.herdrTabId {
            return SerializableHerdrSelection(gatewayTerminalUUID: owner, tabID: tabID)
        }
        if let pending = pendingHerdrSelection,
           selectedTab.splitTree.terminalLeaves.contains(where: { $0.uuid == pending.gatewayTerminalUUID }) {
            return pending
        }
        return nil
    }

    /// All but hidden tmux windows. (id=tmux-hidden-windows)
    var visibleTabs: [TabModel] {
        groupingSnapshot().visibleTabs
    }

    /// Narrowed to the active group in grouped mode.
    var navigationTabs: [TabModel] {
        navigationSnapshot().tabs
    }

    /// The ordering every horizontal-navigation surface uses.
    var orderProjection: TabOrderProjection {
        navigationSnapshot().projection
    }

    var projectSections: [ProjectTabSection] {
        navigationSnapshot().projection.projectSections
    }

    var isProjectGroupingActive: Bool {
        if case .projectGrouped = navigationSnapshot().projection.mode { return true }
        return false
    }

    func visibleIndex(of id: UUID) -> Int? {
        groupingSnapshot().visibleIndexByID[id]
    }

    /// Position among the non-hidden tabs of `id`'s own group; nil for a
    /// hidden or ungrouped tab.
    func groupPosition(of id: UUID) -> Int? {
        groupingSnapshot().groupPositionByID[id]
    }

    func navigationIndex(of id: UUID) -> Int? {
        navigationSnapshot().indexByID[id]
    }

    /// Swipes and keyboard navigation wrap within the displayed order.
    /// Never guess a position if selection is changing during a regroup.
    func adjacentTabID(forward: Bool) -> UUID? {
        let snapshot = navigationSnapshot()
        guard let selectedTabID, let index = snapshot.indexByID[selectedTabID],
              snapshot.tabs.count > 1 else { return nil }
        let count = snapshot.tabs.count
        let target = (index + (forward ? 1 : count - 1)) % count
        return snapshot.tabs[target].id
    }

    /// Workspace siblings in the current presentation, not the navigation set.
    func herdrReorderTabIDs(for tab: TabModel) -> [String]? {
        guard tab.isHerdrWindow, let ownerID = tab.owningGatewayTerminalUUID,
              let workspaceID = tab.herdrWorkspaceId else { return nil }
        let ordered: [TabModel]
        switch orderProjection.mode {
        case .flat:
            ordered = tabs
        case .userGrouped:
            let groupID = TabGroupID.herdr(ownerID: ownerID)
            guard effectiveGroupID(for: tab) == groupID,
                  let group = availableGroups.first(where: { $0.id == groupID }) else { return nil }
            ordered = group.tabIDs.compactMap { self.tab(withID: $0) }
        case .projectGrouped:
            return nil
        }
        return ordered.filter {
            $0.isHerdrWindow && $0.owningGatewayTerminalUUID == ownerID && $0.herdrWorkspaceId == workspaceID
        }.compactMap(\.herdrTabId)
    }

    /// Only groups arranged by their server, herdr and herdr-core, follow its order.
    func synchronizeGroupOrder(_ orderedIDs: [UUID], in groupID: TabGroupID) {
        guard let group = availableGroups.first(where: { $0.id == groupID }) else { return }
        let members = Set(group.tabIDs)
        guard let replacement = TabOrderRules.replacingSubsequence(
            orderedIDs.filter { members.contains($0) }, in: group.tabIDs
        ), replacement != group.tabIDs else { return }
        sidebarGroupTabOrders[groupID.rawValue] = replacement
    }

    /// Grouped lenses update only their own order, so switching modes is lossless.
    @discardableResult
    func moveTabInActiveOrder(movingID: UUID, toTargetID targetID: UUID) -> Bool {
        guard movingID != targetID,
              let movingTab = tab(withID: movingID),
              let targetTab = tab(withID: targetID),
              movingTab.allowsLocalReorder(past: targetTab, inProject: isProjectGroupingActive) else { return false }

        switch orderProjection.mode {
        case .flat:
            guard let from = index(of: movingID), let to = index(of: targetID) else { return false }
            animatedMove(from: from, to: to)

        case .userGrouped:
            guard let sourceGroup = effectiveGroupID(for: movingTab),
                  let targetGroup = effectiveGroupID(for: tab(withID: targetID)),
                  sourceGroup == targetGroup,
                  let ordered = availableGroups.first(where: { $0.id == sourceGroup })?.tabIDs
            else { return false }
            guard let movedOrder = TabOrderRules.moving(movingID, to: targetID, in: ordered)
            else { return false }
            if sourceGroup.kind == .rex {
                guard movingTab.isRexWindow, tab(withID: targetID)?.isRexWindow == true else { return false }
                return setRawOrder(ofRexSession: movedOrder)
            }
            withAnimation(.snappy(duration: 0.28, extraBounce: 0.0)) {
                sidebarGroupTabOrders[sourceGroup.rawValue] = movedOrder
            }
            // tmux order is server state; keep `tabs` aligned for move-window sync.
            if movingTab.isTmuxWindow,
               let fromRaw = index(of: movingID),
               let toRaw = index(of: targetID) {
                animatedMove(from: fromRaw, to: toRaw)
            }

        case .projectGrouped:
            return moveTabInProjectOrder(movingID: movingID, toTargetID: targetID)
        }
        return true
    }

    /// Independent of the top bar's mode, which can stay flat while the sidebar
    /// groups by project. Rejects cross-project targets.
    @discardableResult
    func moveTabInProjectOrder(movingID: UUID, toTargetID targetID: UUID) -> Bool {
        guard movingID != targetID,
              let movingTab = tab(withID: movingID),
              let targetTab = tab(withID: targetID) else { return false }
        let sourceProject = primaryProjectGroupID(for: movingTab)
        guard sourceProject == primaryProjectGroupID(for: targetTab),
              let ordered = buildProjectSections(visibleTabs: visibleTabs)
                .first(where: { $0.id == sourceProject })?
                .tabIDs,
              let movedOrder = TabOrderRules.moving(movingID, to: targetID, in: ordered)
        else { return false }
        withAnimation(.snappy(duration: 0.28, extraBounce: 0.0)) {
            projectTabOrders[sourceProject] = movedOrder
        }
        return true
    }

    /// A Rex session's tabs keep its server's order, which is the order
    /// they have in `tabs`: a move rearranges them there, in the slots they
    /// hold, and the drop tells the server.
    private func setRawOrder(ofRexSession orderedIDs: [UUID]) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        let windows = orderedIDs.filter { byID[$0]?.isRexWindow == true }
        guard !windows.isEmpty,
              let replacement = TabOrderRules.replacingSubsequence(windows, in: tabs.map(\.id)) else { return false }
        withAnimation(.snappy(duration: 0.28, extraBounce: 0.0)) {
            tabs = replacement.compactMap { byID[$0] }
        }
        return true
    }

    func setActiveOrder(_ orderedIDs: [UUID]) {
        let live = Set(tabs.map(\.id))
        let normalized = orderedIDs.filter { live.contains($0) }
        guard !normalized.isEmpty else { return }

        switch orderProjection.mode {
        case .flat:
            let orderedSet = Set(normalized)
            let slots = tabs.indices.filter { orderedSet.contains(tabs[$0].id) }
            let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
            let orderedTabs = normalized.compactMap { byID[$0] }
            animatedPermute(slots: slots, newOrder: orderedTabs)
        case .userGrouped(let groupID):
            guard let groupID else { return }
            if groupID.kind == .rex {
                _ = setRawOrder(ofRexSession: normalized)
                return
            }
            sidebarGroupTabOrders[groupID.rawValue] = normalized
        case .projectGrouped:
            guard let first = normalized.first,
                  let firstTab = tab(withID: first) else { return }
            let projectID = primaryProjectGroupID(for: firstTab)
            guard normalized.allSatisfy({
                tab(withID: $0).map { primaryProjectGroupID(for: $0) == projectID } ?? false
            }) else { return }
            projectTabOrders[projectID] = normalized
        }
    }

    /// Replaces only `orderedIDs`' slots, so interleaved tabs keep their positions.
    func setActiveOrderSubsequence(_ orderedIDs: [UUID]) {
        switch orderProjection.mode {
        case .flat:
            guard let replacement = TabOrderRules.replacingSubsequence(
                orderedIDs,
                in: tabs.map(\.id)
            ) else { return }
            let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
            withAnimation(.snappy(duration: 0.28, extraBounce: 0.0)) {
                tabs = replacement.compactMap { byID[$0] }
            }
        case .userGrouped:
            guard let firstID = orderedIDs.first, let firstTab = tab(withID: firstID),
                  let groupID = effectiveGroupID(for: firstTab),
                  orderedIDs.allSatisfy({ effectiveGroupID(for: tab(withID: $0)) == groupID }),
                  let fullOrder = availableGroups.first(where: { $0.id == groupID })?.tabIDs,
                  let replacement = TabOrderRules.replacingSubsequence(
                    orderedIDs,
                    in: fullOrder
                  ) else { return }
            if groupID.kind == .rex {
                _ = setRawOrder(ofRexSession: orderedIDs)
                return
            }
            sidebarGroupTabOrders[groupID.rawValue] = replacement
            // Keep the canonical sibling slots aligned for multiplexer drags.
            let rawIDs = tabs.map(\.id)
            if let rawReplacement = TabOrderRules.replacingSubsequence(
                orderedIDs,
                in: rawIDs
            ) {
                let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
                tabs = rawReplacement.compactMap { byID[$0] }
            }
        case .projectGrouped:
            guard let first = orderedIDs.first,
                  let firstTab = tab(withID: first) else { return }
            let projectID = primaryProjectGroupID(for: firstTab)
            guard let fullOrder = projectSections.first(where: { $0.id == projectID })?.tabIDs,
                  let replacement = TabOrderRules.replacingSubsequence(
                    orderedIDs,
                    in: fullOrder
                  ) else { return }
            projectTabOrders[projectID] = replacement
        }
    }

    func moveProjectSection(_ movingID: ProjectGroupID, to targetID: ProjectGroupID) {
        guard movingID != targetID else { return }
        var ids = buildProjectSections(visibleTabs: visibleTabs).map(\.id)
        guard let from = ids.firstIndex(of: movingID),
              let to = ids.firstIndex(of: targetID) else { return }
        let moved = ids.remove(at: from)
        ids.insert(moved, at: to)
        withAnimation(.snappy(duration: 0.22, extraBounce: 0.0)) {
            projectGroupOrder = TabOrderRules.mergingLivePermutation(
                ids,
                into: projectGroupOrder
            )
        }
    }

    func moveProjectSection(_ id: ProjectGroupID, delta: Int) {
        let ids = buildProjectSections(visibleTabs: visibleTabs).map(\.id)
        guard let index = ids.firstIndex(of: id),
              ids.indices.contains(index + delta) else { return }
        moveProjectSection(id, to: ids[index + delta])
    }

    // MARK: - Scope navigation (groups / projects)

    nonisolated enum ScopeKey: Hashable {
        case group(TabGroupID)
        case project(ProjectGroupID)
    }

    /// So returning to a scope lands on the tab you left.
    private func rememberSelectionScope(of tab: TabModel) {
        if let group = effectiveGroupID(for: tab) {
            lastSelectedTabByScope[.group(group)] = tab.id
        }
        lastSelectedTabByScope[.project(primaryProjectGroupID(for: tab))] = tab.id
    }

    func firstNavigableTabID(in tabIDs: [UUID]) -> UUID? {
        tabIDs.first { tab(withID: $0)?.isHiddenTmuxWindow == false }
    }

    /// The remembered tab if still navigable, else the first navigable one.
    func preferredTabID(in tabIDs: [UUID], scope: ScopeKey) -> UUID? {
        if let remembered = lastSelectedTabByScope[scope],
           tabIDs.contains(remembered),
           tab(withID: remembered)?.isHiddenTmuxWindow == false {
            return remembered
        }
        return firstNavigableTabID(in: tabIDs)
    }

    func preferredTabID(inGroup group: TabGroup) -> UUID? {
        preferredTabID(in: group.tabIDs, scope: .group(group.id))
    }

    func preferredTabID(inProjectSection section: ProjectTabSection) -> UUID? {
        preferredTabID(in: section.tabIDs, scope: .project(section.id))
    }

    nonisolated struct ScopeInfo {
        let key: ScopeKey
        let title: String?
        /// Matches `orderProjection.navigationTabIDs` once this scope is active.
        let tabIDs: [UUID]
    }

    /// Wraps, skipping scopes with no navigable tab. Nil in flat mode or with one scope.
    func neighborScope(offset: Int) -> ScopeInfo? {
        guard let list = scopeList(), list.scopes.count > 1 else { return nil }
        let count = list.scopes.count
        return list.scopes[((list.activeIndex + offset) % count + count) % count]
    }

    /// Nil in flat mode or when the active scope can't be found.
    func scopeList() -> (scopes: [ScopeInfo], activeIndex: Int)? {
        let projection = orderProjection
        let scopes: [ScopeInfo]
        let activeIndex: Int?
        switch projection.mode {
        case .flat:
            return nil
        case .userGrouped(let groupID):
            let visible = Set(groupingSnapshot().visibleTabs.map(\.id))
            scopes = orderedGroups.compactMap { group in
                let ids = group.tabIDs.filter(visible.contains)
                return ids.isEmpty ? nil : ScopeInfo(key: .group(group.id), title: group.title, tabIDs: ids)
            }
            activeIndex = groupID.flatMap { id in scopes.firstIndex { $0.key == .group(id) } }
        case .projectGrouped:
            scopes = projection.projectSections
                .filter { !$0.tabIDs.isEmpty }
                .map { ScopeInfo(key: .project($0.id), title: $0.title, tabIDs: $0.tabIDs) }
            activeIndex = projection.activeProjectID.flatMap { id in scopes.firstIndex { $0.key == .project(id) } }
        }
        guard !scopes.isEmpty, let activeIndex else { return nil }
        return (scopes, activeIndex)
    }

    func firstTabIDInNeighborScope(offset: Int) -> UUID? {
        guard let scope = neighborScope(offset: offset) else { return nil }
        return preferredTabID(in: scope.tabIDs, scope: scope.key)
    }

    var availableGroups: [TabGroup] {
        groupingSnapshot().availableGroups
    }

    /// Sidebar order; groups without a saved position go last.
    var orderedGroups: [TabGroup] {
        let snapshot = groupingSnapshot()
        let groupOrder = sidebarGroupOrder
        if let cached = orderedGroupsCache,
           cached.revision == snapshot.revision,
           cached.order == groupOrder {
            return cached.groups
        }
        let groups = snapshot.availableGroups
        let result: [TabGroup]
        if groupOrder.isEmpty {
            result = groups
        } else {
            let orderIndex = Dictionary(uniqueKeysWithValues: groupOrder.enumerated().map { ($0.element, $0.offset) })
            result = groups.enumerated().sorted { lhs, rhs in
                let l = orderIndex[lhs.element.id.rawValue] ?? Int.max
                let r = orderIndex[rhs.element.id.rawValue] ?? Int.max
                if l != r { return l < r }
                return lhs.offset < rhs.offset
            }.map { $0.element }
        }
        orderedGroupsCache = (snapshot.revision, groupOrder, result)
        return result
    }

    /// Resolve before removal, while the closing tab still belongs to its scope.
    /// Server updates may remove several tabs in a single reconciliation.
    func selectionAfterRemovingTabs(_ removedIDs: Set<UUID>) -> UUID? {
        guard let closingID = selectedTabID, removedIDs.contains(closingID) else {
            return selectedTabID
        }

        // A gateway usually enters history when the session starts, before
        // the user has even visited a second window. Prefer working tabs.
        let closingTab = tab(withID: closingID)
        func successor(in order: [UUID]) -> UUID? {
            guard let index = order.firstIndex(of: closingID) else { return nil }
            let members = Set(order)
            func candidate(includingGateways: Bool) -> UUID? {
                func available(_ id: UUID) -> Bool {
                    guard members.contains(id), !removedIDs.contains(id),
                          let tab = tab(withID: id), isUsableFallback(tab) else { return false }
                    return includingGateways || !tab.isMultiplexerGateway
                }
                return selectionHistory.last(where: available)
                    ?? order[(index + 1)...].first(where: available)
                    ?? order[..<index].last(where: available)
            }

            if closingTab?.isMultiplexerWindow == true, let workingTab = candidate(includingGateways: false) {
                return workingTab
            }
            return candidate(includingGateways: true)
        }

        // Exhaust the closing tab's group or project before changing scope.
        if let scopes = scopeList()?.scopes {
            if let scope = scopes.first(where: { $0.tabIDs.contains(closingID) }),
               let sibling = successor(in: scope.tabIDs) {
                return sibling
            }
            if let next = successor(in: scopes.flatMap(\.tabIDs)) { return next }
        } else if case .flat = orderProjection.mode, let session = closingTab?.multiplexerWindowGroupID {
            // Keep flat tab order while preferring windows from this session.
            let windows = tabs.compactMap { $0.multiplexerWindowGroupID == session ? $0.id : nil }
            if let sibling = successor(in: windows) { return sibling }
        }
        return successor(in: tabs.map(\.id))
    }

    private func groupTitle(for id: TabGroupID, tabIDs: [UUID], byID: [UUID: TabModel]) -> String {
        if id.kind == .rex {
            // Several servers and sessions can be open at once; name each.
            let members = tabIDs.compactMap { byID[$0] }
            // With no attached windows the gateway is the only member.
            guard let tab = members.first(where: { $0.isRexWindow }) ?? members.first(where: { $0.rexGatewayUUID != nil })
            else { return id.title }
            let server = RexController.controller(forTab: tab)?.serverName
            return TabOrderRules.scopeTitle(components: [server, tab.rexSessionLabel], fallback: id.title)
        }
        if id.kind == .herdr {
            let tabs = tabIDs.compactMap { byID[$0] }
            let gateway = tabs.first(where: { $0.isHerdrGateway })
            let session = gateway?.herdrSessionName
                ?? tabs.first?.owningGatewayTerminalUUID
                    .flatMap { HerdrController.controller(forGateway: $0)?.sessionName }
            let components = gateway.map { gatewayNaming(for: $0).menuComponents(session: session) } ?? [session]
            return TabOrderRules.scopeTitle(components: components, fallback: id.title)
        }
        if id.kind == .herdrCore {
            // Several hosts each have a herdr-core family; name them apart.
            guard let gateway = tabIDs.compactMap({ byID[$0] }).first(where: { $0.isHerdrCoreGateway }),
                  let ownerID = Self.herdrCoreOwnerID(for: gateway) else { return id.title }
            let session = HerdrCoreController.controller(forGateway: ownerID)?.sessionName
            return TabOrderRules.scopeTitle(
                components: gatewayNaming(for: gateway).menuComponents(session: session),
                fallback: id.title
            )
        }
        guard id.kind == .tmux else { return id.title }
        if let gateway = tabIDs.compactMap({ byID[$0] }).first(where: { $0.isTmuxGateway }) {
            return TabOrderRules.scopeTitle(
                components: gatewayNaming(for: gateway).menuComponents(session: gateway.tmuxSessionName),
                fallback: id.title
            )
        }
        return id.title
    }

    func gatewayNaming(for gateway: TabModel) -> GatewayNaming {
        let isLocal = Self.isLocal(gateway)
        return GatewayNaming(machine: isLocal ? nil : gatewayMachineName(for: gateway), isLocal: isLocal)
    }

    /// Profile name, else the host without an mDNS suffix.
    private func gatewayMachineName(for gateway: TabModel) -> String? {
        let pane = Self.groupingPane(for: gateway)
        if let profileID = pane?.asTerminal?.sourceProfileID,
           let name = ConnectionProfileManager.shared.profile(for: profileID)?.name
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }
        guard let host = groupHostLabel(for: gateway) else {
            return pane.flatMap(Self.groupingConnectionConfig)?.displayName
        }
        return host.hasSuffix(".local") ? String(host.dropLast(".local".count)) : host
    }

    func effectiveGroupID(for tab: TabModel?) -> TabGroupID? {
        guard let tab else { return nil }
        return groupingSnapshot().effectiveIDs[tab.id]
    }

    /// A gateway and the tabs of its server here, ignoring group overrides.
    func serverFamilyTabIDs(ownerID: UUID) -> [UUID] {
        tabs.compactMap { $0.projectionOwnerID == ownerID ? $0.id : nil }
    }

    func setGroupOverride(for tabID: UUID, to groupID: TabGroupID) {
        // A Rex group holds its session's tabs only.
        guard let tab = tab(withID: tabID), tab.rexGatewayUUID == nil || tab.isRexWindow,
              groupID.kind != .rex else { return }
        let validIDs = Set(groupingSnapshot().groupOrder)
        guard validIDs.contains(groupID) else { return }
        tabGroupOverrides[tabID] = groupID
        if let key = tab.placementKey { layout.setGroup(groupID.rawValue, for: key) }
        if selectedTabID == tabID {
            activeGroupID = groupID
        }
    }

    func clearGroupOverride(for tabID: UUID) {
        guard let tab = tab(withID: tabID) else { return }
        tabGroupOverrides.removeValue(forKey: tabID)
        if let key = tab.placementKey { layout.setGroup(nil, for: key) }
        if selectedTabID == tabID {
            activeGroupID = effectiveGroupID(for: tab)
        }
    }

    func markGroupingInputsChanged(for tabID: UUID) {
        guard let tab = tab(withID: tabID) else { return }
        tab.markGroupingInputsChanged()
        guard isGroupedModeEnabled else { return }
        if selectedTabID == tabID {
            activeGroupID = effectiveGroupID(for: tab)
        } else {
            normalizeGroupingSelection()
        }
    }

    func clearStaleGroupOverrides() {
        let validIDs = Set(groupingSnapshot().groupOrder)
        let filtered = tabGroupOverrides.filter { tabID, groupID in
            tab(withID: tabID) != nil && validIDs.contains(groupID)
        }
        if filtered.count != tabGroupOverrides.count {
            tabGroupOverrides = filtered
        }
    }

    func tab(withID id: UUID) -> TabModel? {
        index(of: id).map { tabs[$0] }
    }

    private func isUsableFallback(_ tab: TabModel) -> Bool {
        !tab.isHiddenTmuxWindow && !(tab.awaitingTmuxReconcile && tab.splitTree.isEmpty)
    }

    /// Repairs a missing or hidden selection. (id=tmux-hidden-windows)
    func repairSelectionIfNeeded() {
        if let id = selectedTabID,
           let current = tabs.first(where: { $0.id == id }),
           !current.isHiddenTmuxWindow { return }
        // Last resort; with several gateways the pick is arbitrary. Callers that
        // know their gateway select first. (id=tmux-detach-reselect-own-gateway)
        let groupFallback = activeGroupID.flatMap { groupID in
            tabs.first { isUsableFallback($0) && effectiveGroupID(for: $0) == groupID }
        }
        let fallback = groupFallback
            ?? tabs.first(where: { $0.isTmuxGateway && isUsableFallback($0) })
            ?? tabs.first(where: isUsableFallback)
            ?? tabs.first
        selectedTabID = fallback?.id
        if let fallback { pendingScrollToTabID = fallback.id }
    }

    /// After the active group dissolves, e.g. a tmux gateway detached.
    func revalidateGroupingSelection() {
        normalizeGroupingSelection()
    }

    private func normalizeGroupingSelection() {
        clearStaleGroupOverrides()
        guard isGroupedModeEnabled, !isProjectGroupingActive else { return }
        let groups = availableGroups
        if let activeGroupID,
           groups.contains(where: { $0.id == activeGroupID }) {
            if effectiveGroupID(for: selectedTab) != activeGroupID,
               let first = visibleTabs.first(where: { effectiveGroupID(for: $0) == activeGroupID }) {
                selectedTabID = first.id
            }
            return
        }
        if let selectedGroup = effectiveGroupID(for: selectedTab) {
            activeGroupID = selectedGroup
            return
        }
        activeGroupID = effectiveGroupID(for: visibleTabs.first)
        if selectedTabID == nil {
            selectedTabID = visibleTabs.first?.id
        }
    }

    private func autoGroupIDs(for groupableTabs: [TabModel]) -> [UUID: TabGroupID] {
        var hostByTab: [UUID: String] = [:]
        var hostCounts: [String: Int] = [:]

        for tab in groupableTabs {
            guard let host = Self.groupHost(for: tab, allTabs: tabs) else { continue }
            hostByTab[tab.id] = host
            hostCounts[host, default: 0] += 1
        }

        var ids: [UUID: TabGroupID] = [:]
        for tab in groupableTabs {
            if tab.isRexWindow, let ownerID = tab.rexGatewayUUID, let sessionID = tab.rexSessionId {
                ids[tab.id] = .rex(ownerID: ownerID, sessionID: sessionID)
            } else if let ownerID = tab.rexGatewayUUID {
                ids[tab.id] = .rex(ownerID: ownerID, sessionID: tab.rexGatewayGroupSessionID ?? "")
            } else if let ownerID = Self.herdrCoreOwnerID(for: tab) {
                ids[tab.id] = .herdrCore(ownerID: ownerID)
            } else if let ownerID = TmuxTabBadgeResolver.herdrOwnerID(for: tab) {
                ids[tab.id] = .herdr(ownerID: ownerID)
            } else if let ownerID = Self.tmuxOwnerID(for: tab) {
                ids[tab.id] = .tmux(ownerID: ownerID)
            } else if let host = hostByTab[tab.id] {
                if let network = TabGroupID.ipNetworkGroup(for: host) {
                    ids[tab.id] = .remoteNetwork(network)
                } else if (hostCounts[host] ?? 0) > 1 {
                    ids[tab.id] = .remoteHost(host)
                } else if let domain = TabGroupID.registrableDomain(for: host) {
                    ids[tab.id] = .remoteDomain(domain)
                } else {
                    ids[tab.id] = .remoteHost(host)
                }
            } else if Self.isLocal(tab) {
                ids[tab.id] = .local
            } else if Self.isBrowser(tab) {
                ids[tab.id] = .browser
            } else {
                ids[tab.id] = .other(Self.fallbackGroupTitle(for: tab))
            }
        }
        return ids
    }

    /// The gateway terminal UUID a herdr-core tab family hangs off.
    static func herdrCoreOwnerID(for tab: TabModel) -> UUID? {
        if tab.isHerdrCoreWindow { return tab.owningGatewayTerminalUUID }
        guard tab.isHerdrCoreGateway else { return nil }
        return tab.splitTree.terminalLeaves.first(where: { $0.herdrCoreController != nil })?.uuid
    }

    private static func isLocal(_ tab: TabModel) -> Bool {
        guard let pane = groupingPane(for: tab),
              let config = groupingConnectionConfig(for: pane) else { return false }
        if case .local = config { return true }
        return false
    }

    private static func isBrowser(_ tab: TabModel) -> Bool {
        guard let pane = groupingPane(for: tab),
              let config = groupingConnectionConfig(for: pane) else { return false }
        if case .browser = config { return true }
        return false
    }

    private static func tmuxOwnerID(for tab: TabModel) -> UUID? {
        if let owner = TmuxTabBadgeResolver.ownerID(for: tab) {
            return owner
        }
        if tab.isTmuxWindow {
            return tab.owningGatewayTerminalUUID
        }
        let hasLiveTmuxPane = tab.splitTree.contains { $0.asTerminal?.tmuxPaneBinding != nil }
        return hasLiveTmuxPane ? tab.owningGatewayTerminalUUID : nil
    }

    func groupHostLabel(for tab: TabModel) -> String? {
        Self.groupHost(for: tab, allTabs: tabs)
    }

    private static func groupHost(for tab: TabModel, allTabs: [TabModel]) -> String? {
        if let pane = groupingPane(for: tab),
           let config = groupingConnectionConfig(for: pane),
           let host = groupHost(for: config) {
            return host
        }
        if tab.isTmuxWindow,
           let owner = tab.owningGatewayTerminalUUID,
           let gateway = allTabs.first(where: { TmuxTabBadgeResolver.ownerID(for: $0) == owner }),
           let pane = groupingPane(for: gateway),
           let config = groupingConnectionConfig(for: pane) {
            return groupHost(for: config)
        }
        return nil
    }

    private static func groupingPane(for tab: TabModel) -> SplitPaneView? {
        // Floating overlays never determine the host tab's group. Focusing a
        // browser or a local multiplexer split also keeps the terminal's group.
        guard let root = tab.splitTree.root else { return tab.splitTree.first ?? tab.focusedPane }
        let pane = tab.focusedPane.flatMap { root.contains($0) ? $0 : nil } ?? root.leftmostLeaf()
        if pane is BrowserPaneView || (tab.isMultiplexerWindow && pane is any ConnectionPane), tab.splitTree.isSplit,
           let terminal = root.leaves().first(where: { $0.asTerminal != nil }) {
            return terminal
        }
        return pane
    }

    private static func groupingConnectionConfig(for pane: SplitPaneView) -> ConnectionConfig? {
        if let remotePane = pane as? any ConnectionPane {
            return remotePane.connectionConfig
        }
        guard let terminal = pane.asTerminal else { return nil }
        if let embeddedProvider = terminal.session as? EmbeddedConnectionConfigProviding,
           let embeddedConfig = embeddedProvider.activeEmbeddedConnectionConfig {
            return embeddedConfig
        }
        return terminal.connectionConfig
    }

    private static func groupHost(for config: ConnectionConfig) -> String? {
        if let ssh = config.underlyingSSHConfig {
            return TabGroupID.normalizeHost(ssh.host)
        }
        switch config {
        case .ec2Console(let ec2):
            return TabGroupID.normalizeHost(ec2.sshHost)
        case .kubernetes(let kube):
            return TabGroupID.normalizeHost(kube.nodeName)
        case .trzszTransfer(_, _, let host):
            return TabGroupID.normalizeHost(host)
        case .console(let console):
            return TabGroupID.normalizeHost(console.instanceLabel)
        case .vnc(let vnc):
            return TabGroupID.normalizeHost(vnc.host)
        case .kvm(let kvm):
            return TabGroupID.normalizeHost(kvm.host)
        default:
            return nil
        }
    }

    private static func fallbackGroupTitle(for tab: TabModel) -> String {
        if let pane = groupingPane(for: tab),
           let config = groupingConnectionConfig(for: pane) {
            switch config {
            case .console:
                return String(localized: "Cloud Consoles", comment: "Tab group title for cloud console sessions")
            case .kubernetes:
                return String(localized: "Kubernetes", comment: "Tab group title for Kubernetes sessions")
            default:
                return String(localized: "Other", comment: "Tab group title for uncategorized terminals")
            }
        }
        return String(localized: "Other", comment: "Tab group title for uncategorized terminals")
    }

    func index(of id: UUID) -> Int? {
        // Reading `tabs` keeps the observation dependency the scan had.
        let tabs = self.tabs
        if let cache = indexByIDCache { return cache[id] }
        // First occurrence wins, as `firstIndex` did.
        let cache = Dictionary(firstWins: tabs.enumerated().map { ($1.id, $0) })
        indexByIDCache = cache
        return cache[id]
    }

    /// Rebuilt lazily after `tabs` changes; lookups run per tab per render.
    @ObservationIgnored private var indexByIDCache: [UUID: Int]?

    // MARK: - Displayed-tab reveal

    private func beginTabSwitchAnimationGate() {
        guard !SettingsStore.shared.value(Settings.Tabs.barAnimationsDisabled) else { return }
        isTabSwitchAnimating = true
        tabSwitchAnimationTimer?.invalidate()
        // The spring settles in ~0.4s and has no completion callback.
        tabSwitchAnimationTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.endTabSwitchAnimationGate() }
        }
    }

    private func endTabSwitchAnimationGate() {
        tabSwitchAnimationTimer?.invalidate()
        tabSwitchAnimationTimer = nil
        guard isTabSwitchAnimating else { return }
        isTabSwitchAnimating = false
        for tab in tabs { tab.flushDeferredTitle() }
    }

    /// A failed or ended controller lifts the hold so its error card shows.
    private func isAwaitingGatewayReveal(for tab: TabModel) -> Bool {
        guard let projection = pendingProjection, revealedProjectionOwner != projection.owner,
              tab.splitTree.contains(where: { $0.uuid == projection.owner }) else { return false }
        switch projection {
        case .herdr:
            guard let controller = HerdrController.controller(forGateway: projection.owner) else { return true }
            return !controller.didEnd && (controller.connectionError == nil || controller.isReconnectPending)
        case .core:
            guard let controller = HerdrCoreController.controller(forGateway: projection.owner) else { return true }
            return !controller.didEnd && controller.phase == .connecting
        case .rex:
            guard let controller = RexController.controller(forGateway: projection.owner) else { return true }
            // Reused connections can be connected while attaching a saved session.
            return !controller.didEnd && (controller.phase == .connecting || controller.phase == .connected)
        }
    }

    /// Keep the gateway off screen while its projected tab returns.
    func displaySelectedTabImmediately() {
        guard let selectedTabID, let tab = selectedTab else { return }
        if isAwaitingGatewayReveal(for: tab) {
            scheduleGatewayReveal(targetID: tab.id)
            return
        }
        displayedTabID = selectedTabID
    }

    /// One deadline per selection. Background topology changes can call
    /// syncDisplayedTab repeatedly and must never postpone access to recovery.
    private func scheduleGatewayReveal(targetID: UUID) {
        guard gatewayRevealTask == nil, displayedTabID != targetID else { return }
        heldGatewayViews = selectedTab?.splitTree.terminalLeaves ?? []
        for view in heldGatewayViews {
            view.setWaitingForGatewayReveal(true, restoreFocus: false)
        }
        gatewayRevealTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard let self, self.selectedTabID == targetID else { return }
            self.gatewayRevealTask = nil
            guard self.displayedTabID != targetID else { return }
            self.displayedTabID = targetID
        }
    }

    /// Closing the displayed tab before its successor has drawn leaves nothing
    /// to show but the reveal backdrop. Returns true when the caller must not
    /// close now: `close` reruns it once the successor draws (or after 150ms).
    func holdClose(of closingID: UUID, untilDrawn successorID: UUID?, close: @escaping @MainActor () -> Void) -> Bool {
        if let releasing = heldCloses[closingID] { return !releasing }
        guard closingID == displayedTabID, let successorID,
              let successor = tab(withID: successorID) else { return false }
        let pending = successor.splitTree.shownTerminalLeaves.filter { !$0.hasRenderedFirstFrame }
        guard !pending.isEmpty else { return false }

        heldCloses[closingID] = false
        let release: @MainActor () -> Void = { [weak self] in
            guard let self, self.heldCloses[closingID] == false else { return }
            self.heldCloses[closingID] = true
            close()
            self.heldCloses[closingID] = nil
        }
        // Hidden at opacity 0, it renders without showing.
        for pane in successor.splitTree.shownLeaves { pane.setOcclusion(true) }
        for view in pending {
            view.notifyOnFirstFrame { [weak self] in
                guard let self, let successor = self.tab(withID: successorID),
                      successor.splitTree.shownTerminalLeaves.allSatisfy({ $0.hasRenderedFirstFrame }) else { return }
                // Off the first-frame callback loop.
                Task { @MainActor in release() }
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            release()
        }
        return true
    }

    /// Reveals at once if the target has presented, else waits for first frames
    /// and fails open after 600ms.
    func syncDisplayedTab() {
        displayRevealGeneration += 1
        let generation = displayRevealGeneration

        guard let target = selectedTab else {
            if tabs.isEmpty {
                displayedTabID = nil
            } else {
                // Repairing re-enters here via the selection didSet.
                repairSelectionIfNeeded()
            }
            return
        }
        // Don't flash the gateway card before it selects its saved tab.
        if isAwaitingGatewayReveal(for: target) {
            scheduleGatewayReveal(targetID: target.id)
            return
        }
        gatewayRevealTask?.cancel()
        gatewayRevealTask = nil
        if displayedTabID == target.id {
            // Settled, unless a placeholder just received its first panes.
            let isFirstContent = !target.splitTree.isEmpty
                && target.splitTree.shownTerminalLeaves.allSatisfy { !$0.hasRenderedFirstFrame }
            if !isFirstContent { return }
            displayedTabID = nil
        }

        if let displayed = displayedTabID, !tabs.contains(where: { $0.id == displayed }) {
            displayedTabID = nil
        }

        // Minimized panes have no surface until shown; they never draw here.
        let pending = target.splitTree.shownTerminalLeaves.filter { !$0.hasRenderedFirstFrame }
        if pending.isEmpty {
            displayedTabID = target.id
            return
        }

        // During rapid key-repeat scrubbing, skip registering first-frame
        // waiters or 600ms timeout tasks on cold intermediate tabs we're flying
        // past; `flushRapidTabSwitchIfNeeded()` reveals the landed tab cleanly.
        if isRapidTabSwitching {
            return
        }

        // Capture the id only; capturing the tab would cycle through its terminal.
        let targetID = target.id
        for view in pending {
            view.notifyOnFirstFrame { [weak self] in
                guard let self, self.displayRevealGeneration == generation else { return }
                guard self.displayedTabID != targetID else { return }
                guard let target = self.tab(withID: targetID) else { return }
                guard target.splitTree.shownTerminalLeaves.allSatisfy({ $0.hasRenderedFirstFrame }) else { return }
                self.displayedTabID = targetID
            }
        }

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, self.displayRevealGeneration == generation else { return }
            guard self.displayedTabID != targetID else { return }
            Ghostty.logger.warning("Tab reveal timed out waiting for first frame; revealing anyway")
            self.displayedTabID = targetID
            guard let target = self.tab(withID: targetID) else { return }
            for view in target.splitTree.terminalLeaves where (view.isTmuxPane || view.isHerdrPane) && !view.hasRenderedFirstFrame {
                _ = view.reassertVisibleIfNeeded(
                    shouldFocus: view === target.focusedPane,
                    reason: "tab-reveal-fail-open"
                )
            }
        }
    }
}

// MARK: - Source-compat typealias

typealias TerminalTab = TabModel
