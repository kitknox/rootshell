//
//  RexClientActions.swift
//  rootshell
//
//  The actions this client offers other clients (`rex open`, `rex do`),
//  the server's own actions it can run, and the answers it sends back for
//  a perform, a prompt or a relayed call.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// Server actions can have arbitrary argument schemas. Only read the
/// fields needed to show them in the menu.
nonisolated struct RexActionInfo: Decodable, Equatable, Sendable {
    var name: String
    var kind: String?
    var title: String?
}

nonisolated struct RexClientActionInfo: Encodable, Sendable {
    var name: String
    let kind = "client"
    var title: String
    var description: String?
    var category: String
    var args: Schema?

    struct Schema: Encodable, Sendable {
        let type = "object"
        var properties: [String: Property]
        var required: [String] = []

        struct Property: Encodable, Sendable {
            let type = "string"
            let description: String
            var `enum`: [String]?
        }
    }
}

/// Only the sidebar in the gateway's window owns its current collapsed groups.
nonisolated struct RexSessionDisclosureChange: Sendable {
    let gateway: UUID
    let action: RexClientAction
    let target: String
    let groups: Set<String>

    func apply(to collapsed: inout Set<String>) {
        switch action {
        case .collapseSession: collapsed.insert(target)
        case .expandSession: collapsed.remove(target)
        case .collapseOthers:
            collapsed.formUnion(groups)
            collapsed.remove(target)
        default: break
        }
    }
}

/// The actions this client performs itself, by the names bindings and
/// `rex do` use for them.
nonisolated enum RexClientAction: String, CaseIterable, Sendable {
    case openURL = "client.url.open"
    case newSession = "session.new"
    case newSessionOnHost = "session.new.on_host"
    case switchSession = "session.switch"
    case selectSession = "session.select"
    case nextSession = "session.next"
    case previousSession = "session.previous"
    case renameSession = "session.rename"
    case closeSession = "session.close"
    case undoClose = "session.undo_close"
    case refreshSessions = "session.refresh"
    case collapseSession = "session.collapse"
    case expandSession = "session.expand"
    case collapseOthers = "session.collapse_others"
    case moveTabToPreviousSession = "client.tab.move_to_previous_session"
    case moveTabToNextSession = "client.tab.move_to_next_session"
    case newTab = "client.tab.new"
    case closeTab = "client.tab.close"
    case nextTab = "client.tab.next"
    case previousTab = "client.tab.previous"
    case gotoTab = "client.tab.goto"
    case split = "pane.split"
    case closePane = "pane.close"
    case zoomPane = "pane.zoom"
    case focusPane = "pane.focus"
    case floatPane = "pane.float"
    case newFloatingPane = "pane.new_floating"
    case minimizeFloating = "pane.minimize_floating"
    case minimizeAllFloating = "pane.minimize_all_floating"
    case increaseFontSize = "client.font.increase"
    case decreaseFontSize = "client.font.decrease"
    case resetFontSize = "client.font.reset"

    var info: RexClientActionInfo {
        var info = RexClientActionInfo(name: rawValue, title: title, description: summary, category: category)
        if [.selectSession, .collapseSession, .expandSession, .collapseOthers].contains(self) {
            var schema = RexClientActionInfo.Schema(properties: [
                "session_id": .init(description: "The session ID on this server.")
            ])
            if self == .selectSession {
                schema.required = ["session_id"]
                schema.properties["window_id"] = .init(description: "The window to show in that session.")
            }
            info.args = schema
        }
        return info
    }

    private var title: String {
        switch self {
        case .openURL: return "Open URL"
        case .newSession: return "New Session"
        case .newSessionOnHost: return "New Session on Host…"
        case .switchSession: return "Change Session…"
        case .selectSession: return "Go to Session"
        case .nextSession: return "Next Session"
        case .previousSession: return "Previous Session"
        case .renameSession: return "Rename Session"
        case .closeSession: return "Close Session"
        case .undoClose: return "Undo Close"
        case .refreshSessions: return "Refresh Sessions"
        case .collapseSession: return "Collapse Session"
        case .expandSession: return "Expand Session"
        case .collapseOthers: return "Collapse Other Sessions"
        case .moveTabToPreviousSession: return "Move Tab to Previous Session"
        case .moveTabToNextSession: return "Move Tab to Next Session"
        case .newTab: return "New Tab"
        case .closeTab: return "Close Tab"
        case .nextTab: return "Next Tab"
        case .previousTab: return "Previous Tab"
        case .gotoTab: return "Go to Tab"
        case .split: return "Split Pane"
        case .closePane: return "Close Pane"
        case .zoomPane: return "Zoom Pane"
        case .focusPane: return "Focus Pane"
        case .floatPane: return "Float Pane"
        case .newFloatingPane: return "New Floating Pane"
        case .minimizeFloating: return "Minimize or Show Floating Pane"
        case .minimizeAllFloating: return "Minimize or Show All Floating Panes"
        case .increaseFontSize: return "Increase Font Size"
        case .decreaseFontSize: return "Decrease Font Size"
        case .resetFontSize: return "Reset Font Size"
        }
    }

    private var summary: String? {
        switch self {
        case .openURL: return "Open a URL, or a file on the server, on this device. Takes url."
        case .gotoTab: return "Show the tab at index, counting from 1."
        case .split: return "Split the pane. Takes direction: right, left, down or up."
        case .focusPane: return "Move to the next pane in a direction. Takes direction: right, left, down or up."
        default: return nil
        }
    }

    private var category: String {
        switch self {
        case .openURL: return "Client"
        case .newSession, .newSessionOnHost, .switchSession, .selectSession, .nextSession, .previousSession,
             .renameSession, .closeSession, .undoClose, .refreshSessions, .collapseSession, .expandSession,
             .collapseOthers: return "Session"
        case .newTab, .closeTab, .nextTab, .previousTab, .gotoTab,
             .moveTabToPreviousSession, .moveTabToNextSession: return "Tabs"
        case .increaseFontSize, .decreaseFontSize, .resetFontSize: return "View"
        default: return "Pane"
        }
    }
}

/// Route selectors are parsed before accessing any local profiles. A miss
/// must never silently switch a page to the default network.
nonisolated enum RexBrowserRoute: Equatable, Sendable {
    case network(Path)
    case tailnet
    case exitNode(String)
    case ssh(String, firstHop: Path)
    case tssh(String)
    case profile(String)
    case gateway

    enum Path: Equatable, Sendable {
        case automatic, wifi, cellular, wired, neverCellular, interface(String)

        init(_ text: String) throws {
            switch text {
            case "automatic": self = .automatic
            case "wifi": self = .wifi
            case "cellular": self = .cellular
            case "wired": self = .wired
            case "never-cellular": self = .neverCellular
            default:
                let name = text.dropFirst("interface:".count)
                guard text.hasPrefix("interface:"), !name.isEmpty,
                      name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else {
                    throw RexActionFailure.refused("Invalid browser route or network path")
                }
                self = .interface(String(name))
            }
        }
    }

    init(_ text: String, firstHop: String?) throws {
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard firstHop == nil || parts[0] == "ssh" else {
            throw RexActionFailure.refused("first_hop requires an ssh route")
        }
        if parts.count == 2 {
            let value = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { throw RexActionFailure.refused("Missing route target") }
            switch parts[0] {
            case "ssh": self = .ssh(value, firstHop: try Path(firstHop ?? "automatic"))
            case "tssh": self = .tssh(value)
            case "profile": self = .profile(value)
            case "exit-node": self = .exitNode(value)
            default: self = .network(try Path(text))
            }
        } else {
            switch text {
            case "gateway": self = .gateway
            case "tailnet": self = .tailnet
            default: self = .network(try Path(text))
            }
        }
    }
}

/// Only eligible profiles participate. A UUID never falls back to a
/// similarly named profile, even when its original profile is gone.
nonisolated enum RexProfileSelector {
    static func resolve<Profile>(_ selector: String, in profiles: [Profile],
                                 identity: (Profile) -> (id: UUID, name: String)?) throws -> Profile {
        let id = UUID(uuidString: selector)
        let matches = profiles.filter { profile in
            guard let candidate = identity(profile) else { return false }
            return id.map { candidate.id == $0 } ?? (candidate.name == selector)
        }
        guard matches.count == 1, let profile = matches.first else {
            throw RexActionFailure.refused("Specify a unique saved profile name or UUID of the requested type")
        }
        return profile
    }
}

/// A local pane belongs to one Rex window. Its UUID is never a Rex block ID.
nonisolated enum RexLocalPaneAction: String, CaseIterable, Sendable {
    case open = "client.browser.open"
    case list = "client.browser.list"
    case navigate = "client.browser.navigate"
    case route = "client.browser.route"
    case back = "client.browser.back"
    case forward = "client.browser.forward"
    case reload = "client.browser.reload"
    case stop = "client.browser.stop"
    case focus = "client.browser.focus"
    case close = "client.browser.close"

    case openScreen = "client.screen_sharing.open"
    case listScreens = "client.screen_sharing.list"
    case focusScreen = "client.screen_sharing.focus"
    case closeScreen = "client.screen_sharing.close"

    var isScreenSharing: Bool {
        switch self {
        case .openScreen, .listScreens, .focusScreen, .closeScreen: true
        default: false
        }
    }

    enum Placement: String, CaseIterable, Sendable {
        case right, left, down, up, floating
    }

    var info: RexClientActionInfo {
        let title = switch self {
        case .open: "Open Browser Pane"
        case .list: "List Browser Panes"
        case .navigate: "Navigate Browser Pane"
        case .route: "Change Browser Route"
        case .openScreen: "Open Screen Sharing Pane"
        case .listScreens: "List Screen Sharing Panes"
        case .focusScreen: "Focus Screen Sharing Pane"
        case .closeScreen: "Close Screen Sharing Pane"
        case .back: "Go Back"
        case .forward: "Go Forward"
        case .reload: "Reload Page"
        case .stop: "Stop Loading"
        case .focus: "Focus Browser Pane"
        case .close: "Close Browser Pane"
        }
        return RexClientActionInfo(name: rawValue, title: title, category: isScreenSharing ? "Screen Sharing" : "Browser",
                                   args: schema.properties.isEmpty ? nil : schema)
    }

    private var schema: RexClientActionInfo.Schema {
        var args = RexClientActionInfo.Schema(properties: [:])
        if self == .open || self == .navigate {
            args.properties["url"] = .init(description: "An HTTP or HTTPS URL.")
            args.required = ["url"]
        }
        if self == .open || self == .navigate || self == .route {
            args.properties["route"] = .init(description: "automatic, wifi, cellular, wired, never-cellular, interface:NAME, tailnet, exit-node:ID, gateway, ssh:PROFILE, tssh:PROFILE or profile:BROWSER. Profiles take a name or UUID.")
            args.properties["first_hop"] = .init(description: "Network path to the SSH server. Defaults to automatic.")
            if self == .route { args.required = ["route"] }
        }
        if self == .openScreen {
            args.properties["profile"] = .init(description: "Saved Screen Sharing profile name or UUID.")
            args.required = ["profile"]
        }
        if self == .open || self == .openScreen {
            args.properties["placement"] = .init(description: "Where to open the pane. Defaults to right.",
                                                 enum: Placement.allCases.map(\.rawValue))
        } else if self != .list && self != .listScreens {
            args.properties["pane"] = .init(description: "Pane UUID from \(isScreenSharing ? "client.screen_sharing.list" : "client.browser.list"). Defaults to the focused or only pane of this kind in this window.")
        }
        return args
    }

    struct Arguments: Sendable {
        var url: URL?
        var route: RexBrowserRoute?
        var profile: String?
        var placement: Placement = .right
        var pane: UUID?

        func target(in panes: [UUID], focused: UUID?) throws -> UUID {
            if let id = pane ?? focused, panes.contains(id) { return id }
            if pane == nil, panes.count == 1 { return panes[0] }
            throw RexActionFailure.refused("Specify a matching pane UUID in this window.")
        }
    }

    /// Queued Lua actions can arrive without server-side schema checks.
    func arguments(_ data: Data?) throws -> Arguments {
        let properties = schema.properties
        guard let values = try? JSONDecoder().decode([String: String].self, from: data ?? Data("{}".utf8)),
              values.keys.allSatisfy({ properties[$0] != nil }) else {
            throw RexActionFailure.refused("Invalid arguments for \(rawValue)")
        }
        var args = Arguments()
        if properties["url"] != nil {
            guard let text = values["url"], let url = URL(string: text),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url.host()?.isEmpty == false, url.user == nil, url.password == nil,
                  url.port.map({ (1...65535).contains($0) }) ?? true else {
                throw RexActionFailure.refused("\(rawValue) needs an HTTP or HTTPS url without credentials")
            }
            args.url = url
        }
        if let route = values["route"] {
            args.route = try RexBrowserRoute(route, firstHop: values["first_hop"])
        } else if self == .route || values["first_hop"] != nil {
            throw RexActionFailure.refused("Missing route")
        }
        if self == .openScreen {
            guard let profile = values["profile"]?.trimmingCharacters(in: .whitespacesAndNewlines), !profile.isEmpty else {
                throw RexActionFailure.refused("Specify a saved Screen Sharing profile name or UUID")
            }
            args.profile = profile
        }
        if let value = values["placement"] {
            guard let placement = Placement(rawValue: value) else {
                throw RexActionFailure.refused("placement must be right, left, down, up or floating")
            }
            args.placement = placement
        }
        if let value = values["pane"] {
            guard let id = UUID(uuidString: value) else {
                throw RexActionFailure.refused("pane must be a UUID")
            }
            args.pane = id
        }
        return args
    }
}

nonisolated enum RexPreviewAction: String, CaseIterable {
    case open, list, focus, scroll, highlight, reload, close, annotations, comment, reply, resolve, reopen

    var name: String { "client.preview." + rawValue }

    static func named(_ name: String) -> Self? {
        guard let action = name.split(separator: ".").last, let result = Self(rawValue: String(action)),
              result.name == name else { return nil }
        return result
    }

    var info: RexClientActionInfo {
        var schema = RexClientActionInfo.Schema(properties: [:])
        func add(_ key: String, _ description: String, required: Bool = false) {
            schema.properties[key] = .init(description: description)
            if required { schema.required.append(key) }
        }
        if self != .open && self != .list { add("id","Preview pane UUID") }
        switch self {
        case .open:
            add("path","Absolute Markdown path",required:true)
            add("placement","left, right, up, down or floating")
        case .scroll: add("heading","Heading text"); add("line","Source line")
        case .highlight: add("lines","First-last line",required:true)
        case .annotations: add("status","open for unresolved comments")
        case .comment: add("text","Review comment",required:true); add("line","Source line",required:true)
        case .reply: add("text","Reply",required:true); fallthrough
        case .resolve, .reopen: add("comment","Comment UUID",required:true)
        default: break
        }
        return RexClientActionInfo(name:name,title:"Markdown " + rawValue.capitalized,category:"Markdown",args:schema)
    }
}

nonisolated struct RexKeymapRequest: Encodable, Sendable {
    let actions = RexClientAction.allCases.map(\.info) + RexLocalPaneAction.allCases.map(\.info) + RexPreviewAction.allCases.map(\.info)
    /// Block actions come back too: a key can be bound to one.
    var serverActions = "all"
}

nonisolated struct RexKeymapResult: Sendable {
    /// Useful when a paired or tailnet server uses a custom socket.
    let usesRootplexConfig: Bool
    /// The actions the server runs: the configuration file's, then each
    /// block creator's.
    let actions: [RexActionInfo]
    /// The configuration file's bindings, in the order to try them.
    let bindings: [RexBinding]

    /// Read by hand: a binding's arguments are any JSON object, kept as written.
    init(raw: Data) {
        let object = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
        let config = object?["config"] as? [String: Any]
        usesRootplexConfig = (config?["path"] as? String)?.hasSuffix("/rootplex/init.lua") == true
        let actions = object?["actions"] as? [[String: Any]] ?? []
        self.actions = actions.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            return RexActionInfo(name: name, kind: item["kind"] as? String, title: item["title"] as? String)
        }
        let bindings = object?["bindings"] as? [[String: Any]] ?? []
        self.bindings = bindings.compactMap { item in
            guard let keys = item["keys"] as? [String], let action = item["action"] as? String else { return nil }
            let args = item["args"].flatMap { $0 is NSNull ? nil : try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }
            return RexBinding(keys: keys, action: action, args: args, mode: item["mode"] as? String)
        }
    }
}

/// `client.action`: runs one of the server's actions as this client.
nonisolated struct RexRunAction: Encodable, Sendable {
    struct Server: Encodable, Sendable {
        let name: String
        let id: String
    }
    let action: String
    var origin = "palette"
    var sessionId: String?
    var blockId: String?
    var servers: [Server]?

    /// The request with a binding's arguments, which no fixed type describes.
    func payload(args: Data?) throws -> Data {
        let data = try Rex.encoder.encode(self)
        guard let args, var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        object["args"] = try JSONSerialization.jsonObject(with: args)
        return try JSONSerialization.data(withJSONObject: object)
    }
}

/// What `client.action` returns: the client actions the server action
/// queued for this client with `rex.client.queue`, in order.
nonisolated struct RexRunActionResult: Sendable {
    /// Read by hand: the arguments are any JSON object, kept as written.
    let raw: Data

    func queued(sessionID: String?, blockID: String? = nil) -> [RexPerformRequest] {
        guard let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let items = object["client_actions"] as? [[String: Any]] else { return [] }
        return items.enumerated().compactMap { index, item in
            guard let action = item["action"] as? String else { return nil }
            let args = item["args"].flatMap { $0 is NSNull ? nil : try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }
            // Focus can change while Lua runs or an earlier queued action executes.
            // Keep font changes on the original pane and local panes and previews in its window.
            let keepOrigin = switch RexClientAction(rawValue: action) {
            case .increaseFontSize, .decreaseFontSize, .resetFontSize: true
            default: RexLocalPaneAction(rawValue: action) != nil || RexPreviewAction.named(action) != nil
            }
            return RexPerformRequest(callID: "queued-\(index)", action: action, args: args, origin: "script",
                                     sessionID: sessionID, blockID: keepOrigin ? blockID : nil, requesterName: nil)
        }
    }
}

/// `client.reply` payloads. Built by hand: a result passed through from
/// another server keeps its own keys exactly.
nonisolated enum RexAnswer {
    static func result(callID: String, json: Data?) -> Data {
        var data = Data(#"{"call_id":"#.utf8)
        data.append(quoted(callID))
        data.append(Data(#","result":"#.utf8))
        data.append(json ?? Data("null".utf8))
        data.append(Data("}".utf8))
        return data
    }

    static func result(callID: String, object: [String: Any]) -> Data {
        result(callID: callID, json: try? JSONSerialization.data(withJSONObject: object))
    }

    static func error(callID: String, code: String, message: String) -> Data {
        let object: [String: Any] = ["call_id": callID, "error": ["code": code, "message": message]]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private static func quoted(_ string: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: string, options: [.fragmentsAllowed])) ?? Data("\"\"".utf8)
    }
}

/// Why this client did not do what another one asked.
nonisolated struct RexActionFailure: Error, LocalizedError {
    /// `not_supported`, `refused` or `internal`, passed on unchanged.
    let code: String
    let message: String

    var errorDescription: String? { message }

    static func refused(_ message: String) -> RexActionFailure { .init(code: "refused", message: message) }
    static func unsupported(_ message: String) -> RexActionFailure { .init(code: "not_supported", message: message) }
    static func failed(_ message: String) -> RexActionFailure { .init(code: "internal", message: message) }
}

/// Starting a terminal file's download: `com.superlogical.terminal.download_begin`.
nonisolated struct RexDownloadBegin: Encodable, Sendable {
    /// `download:` and a new lower-case UUID.
    let ref: String
    let path: String
    /// The version of a copy kept from an earlier download of `path`.
    var ifNoneMatch: String?
    /// Resolve an embedded asset under its source document's directory.
    var relativeTo: String?
}

nonisolated struct RexDownloadTicket: Decodable, Sendable {
    /// Left out with `notModified`.
    let ticket: String?
    let name: String
    let path: String?
    let size: Int?
    let notModified: Bool?
    /// Left out when the download must not be cached.
    let version: String?
}

nonisolated enum RexBytes {
    static let subprotocol = "rex.data.bytes.v1"
}

// MARK: - Floating layers

nonisolated struct RexNewLayer: Encodable, Sendable {
    let sessionId: String
    let windowId: String?
    let bounds: [Double]
    let layout: RexNewLayout
    var focus = true
}

nonisolated struct RexFloatBlock: Encodable, Sendable {
    static let defaultBounds = [0.15, 0.12, 0.7, 0.7]
    let sessionId: String
    let blockId: String
    let bounds: [Double]
}

nonisolated struct RexLayerRef: Encodable, Sendable {
    let sessionId: String
    let layerId: String
}

nonisolated struct RexLayerState: Encodable, Sendable {
    let sessionId: String
    let layerId: String
    /// `normal` or `minimized`.
    let state: String
    var focus: Bool?
}

nonisolated struct RexResizeLayer: Encodable, Sendable {
    let sessionId: String
    let layerId: String
    let bounds: [Double]
}
