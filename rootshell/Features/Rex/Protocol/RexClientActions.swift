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

/// The actions this client performs itself, by the names bindings and
/// `rex do` use for them.
nonisolated enum RexClientAction: String, CaseIterable, Sendable {
    case openURL = "client.url.open"
    case newTab = "client.tab.new"
    case closeTab = "client.tab.close"
    case nextTab = "client.tab.next"
    case previousTab = "client.tab.previous"
    case gotoTab = "client.tab.goto"
    case split = "pane.split"
    case closePane = "pane.close"
    case zoomPane = "pane.zoom"
    case floatPane = "pane.float"
    case newFloatingPane = "pane.new_floating"
    case minimizeFloating = "pane.minimize_floating"
    case minimizeAllFloating = "pane.minimize_all_floating"

    var info: RexClientActionInfo {
        RexClientActionInfo(name: rawValue, title: title, description: summary, category: category)
    }

    private var title: String {
        switch self {
        case .openURL: return "Open URL"
        case .newTab: return "New Tab"
        case .closeTab: return "Close Tab"
        case .nextTab: return "Next Tab"
        case .previousTab: return "Previous Tab"
        case .gotoTab: return "Go to Tab"
        case .split: return "Split Pane"
        case .closePane: return "Close Pane"
        case .zoomPane: return "Zoom Pane"
        case .floatPane: return "Float Pane"
        case .newFloatingPane: return "New Floating Pane"
        case .minimizeFloating: return "Minimize or Show Floating Pane"
        case .minimizeAllFloating: return "Minimize or Show All Floating Panes"
        }
    }

    private var summary: String? {
        switch self {
        case .openURL: return "Open a URL, or a file on the server, on this device. Takes url."
        case .gotoTab: return "Show the tab at index, counting from 1."
        case .split: return "Split the pane. Takes direction: right, left, down or up."
        default: return nil
        }
    }

    private var category: String {
        switch self {
        case .openURL: return "Client"
        case .newTab, .closeTab, .nextTab, .previousTab, .gotoTab: return "Tabs"
        default: return "Pane"
        }
    }
}

/// A browser is local to one Rex window. Its pane UUID is never a Rex block ID.
nonisolated enum RexBrowserAction: String, CaseIterable, Sendable {
    case open = "client.browser.open"
    case list = "client.browser.list"
    case navigate = "client.browser.navigate"
    case back = "client.browser.back"
    case forward = "client.browser.forward"
    case reload = "client.browser.reload"
    case stop = "client.browser.stop"
    case focus = "client.browser.focus"
    case close = "client.browser.close"

    enum Placement: String, CaseIterable, Sendable {
        case right, left, down, up, floating
    }

    var info: RexClientActionInfo {
        let title = switch self {
        case .open: "Open Browser Pane"
        case .list: "List Browser Panes"
        case .navigate: "Navigate Browser Pane"
        case .back: "Go Back"
        case .forward: "Go Forward"
        case .reload: "Reload Page"
        case .stop: "Stop Loading"
        case .focus: "Focus Browser Pane"
        case .close: "Close Browser Pane"
        }
        return RexClientActionInfo(name: rawValue, title: title, category: "Browser", args: self == .list ? nil : schema)
    }

    private var schema: RexClientActionInfo.Schema {
        var args = RexClientActionInfo.Schema(properties: [:])
        if self == .open || self == .navigate {
            args.properties["url"] = .init(description: "An HTTP or HTTPS URL.")
            args.required = ["url"]
        }
        if self == .open {
            args.properties["placement"] = .init(description: "Where to open the private pane. Defaults to right.",
                                                 enum: Placement.allCases.map(\.rawValue))
        } else if self != .list {
            args.properties["pane"] = .init(description: "Browser UUID from client.browser.list. Defaults to the focused or only browser in this window.")
        }
        return args
    }

    struct Arguments: Sendable {
        var url: URL?
        var placement: Placement = .right
        var pane: UUID?

        func target(in panes: [UUID], focused: UUID?) throws -> UUID {
            if let id = pane ?? focused, panes.contains(id) { return id }
            if pane == nil, panes.count == 1 { return panes[0] }
            throw RexActionFailure.refused("No matching browser in this Rex window. Specify pane from client.browser.list.")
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
        if let value = values["placement"] {
            guard let placement = Placement(rawValue: value) else {
                throw RexActionFailure.refused("placement must be right, left, down, up or floating")
            }
            args.placement = placement
        }
        if let value = values["pane"] {
            guard let id = UUID(uuidString: value) else {
                throw RexActionFailure.refused("pane must be a UUID from client.browser.list")
            }
            args.pane = id
        }
        return args
    }
}

nonisolated struct RexKeymapRequest: Encodable, Sendable {
    let actions = RexClientAction.allCases.map(\.info) + RexBrowserAction.allCases.map(\.info)
    /// Only the configuration file's actions come back: block actions are
    /// reached through the panes themselves.
    var serverActions = "configured"
}

nonisolated struct RexKeymapResult: Decodable, Sendable {
    let actions: [RexActionInfo]?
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
            // A menu action may finish after the user has switched windows.
            let browser = RexBrowserAction(rawValue: action) != nil
            return RexPerformRequest(callID: "queued-\(index)", action: action, args: args, origin: "script",
                                     sessionID: sessionID, blockID: browser ? blockID : nil, requesterName: nil)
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
