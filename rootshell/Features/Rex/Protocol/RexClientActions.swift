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

/// An action as `client.keymap` lists it, in either direction.
nonisolated struct RexActionInfo: Codable, Equatable, Sendable {
    var name: String
    var kind: String?
    var title: String?
    var description: String?
    var category: String?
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

    var info: RexActionInfo {
        RexActionInfo(name: rawValue, kind: "client", title: title, description: summary, category: category)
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

nonisolated struct RexKeymapRequest: Encodable, Sendable {
    let actions: [RexActionInfo]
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

    func queued(sessionID: String?) -> [RexPerformRequest] {
        guard let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let items = object["client_actions"] as? [[String: Any]] else { return [] }
        return items.enumerated().compactMap { index, item in
            guard let action = item["action"] as? String else { return nil }
            let args = item["args"].flatMap { $0 is NSNull ? nil : try? JSONSerialization.data(withJSONObject: $0) }
            return RexPerformRequest(callID: "queued-\(index)", action: action, args: args, origin: "script",
                                     sessionID: sessionID, blockID: nil, requesterName: nil)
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
