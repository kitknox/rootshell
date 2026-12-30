//
//  RexWire.swift
//  rootshell
//
//  Control connection messages of a Rex server: the hello and welcome, the
//  request, response and event envelopes, and the typed events inside them.
//  Unknown message types, events and fields are skipped.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum Rex {
    /// The API revision these shapes were written for.
    static let apiRevision = 57
    static let minimumRevision = 31
    static let controlSubprotocol = "rex.control.v1"
    static let terminalSubprotocol = "rex.data.terminal.v1"
    static let terminalCreator = "com.superlogical.terminal"
    static let terminalDataRef = "terminal"
    /// A hello is never compressed and must stay under this size.
    static let maxHelloBytes = 512

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }
}

nonisolated enum RexError: Error, LocalizedError {
    case closed
    case timedOut(method: String)
    case malformed(String)
    /// The server and this client share no API revision.
    case incompatible(String)
    /// The server turned the caller away (HTTP status and its message).
    case refused(status: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .closed: return "The connection is closed"
        case .timedOut(let method): return "The server did not answer \(method) in time"
        case .malformed(let what): return "Unexpected server message: \(what)"
        case .incompatible(let reason): return reason
        case .refused(_, let message): return message
        }
    }
}

/// A failed request. Branch on `code`, and on `status` for a code not listed.
nonisolated struct RexRemoteError: Error, LocalizedError, Decodable, Equatable {
    let code: String
    let message: String
    let status: Int

    var errorDescription: String? { message }

    static let notFound = "not_found"
    static let sessionNotFound = "session_not_found"
    static let conflict = "conflict"
    static let methodNotFound = "method_not_found"
    static let notSupported = "not_supported"
}

nonisolated struct RexClientInfo: Codable, Equatable {
    var kind = "app"
    var platform: String
    var name: String
    var version: String
    var label: String?
}

nonisolated struct RexHello: Encodable {
    let type = "hello"
    let apiRevision: Int
    let apiMinRevision: Int
    var client: RexClientInfo
    var reconnectToken: String?

    /// The hello as JSON, with the label cut until it fits the size limit.
    func encoded() throws -> Data {
        var hello = self
        var data = try Rex.encoder.encode(hello)
        while data.count >= Rex.maxHelloBytes, let label = hello.client.label, !label.isEmpty {
            hello.client.label = String(label.dropLast(max(1, label.count / 4)))
            data = try Rex.encoder.encode(hello)
        }
        guard data.count < Rex.maxHelloBytes else { throw RexError.malformed("hello is too long") }
        return data
    }
}

nonisolated struct RexWelcome: Decodable, Equatable {
    struct Limits: Decodable, Equatable {
        let maxMessageBytes: Int
    }
    struct Client: Decodable, Equatable {
        let id: String
        let reconnectToken: String
        let resumed: Bool?
    }
    let `protocol`: String
    let limits: Limits
    let client: Client?
    let apiRevision: Int?
    let apiServerRevision: Int?
    let apiMinRevision: Int?
    let features: [String]?
}

/// One message from the server on the control connection.
nonisolated enum RexInbound {
    case welcome(RexWelcome)
    /// `payload` is the method's result as JSON.
    case response(id: String, seq: Int, result: Result<Data, RexRemoteError>)
    case event(seq: Int, RexEvent)
    case unknown

    static func parse(_ data: Data) throws -> RexInbound {
        guard let object = try JSONSerialization.boundedObject(with: data, maxDepth: BoundedJSON.layoutMaxDepth) as? [String: Any],
              let type = object["type"] as? String else {
            throw RexError.malformed("message without a type")
        }
        switch type {
        case "welcome":
            return .welcome(try Rex.decoder.decode(RexWelcome.self, from: data))
        case "response":
            guard let id = object["id"] as? String else { throw RexError.malformed("response without an id") }
            let seq = (object["seq"] as? NSNumber)?.intValue ?? 0
            if let error = object["error"] as? [String: Any] {
                // A refusal in an unknown shape is still this request's answer.
                let remote = (try? Rex.decoder.decode(RexRemoteError.self, from: Self.json(error))) ?? RexRemoteError(
                    code: error["code"] as? String ?? "unknown",
                    message: error["message"] as? String ?? "The server refused the request",
                    status: (error["status"] as? NSNumber)?.intValue ?? 500)
                return .response(id: id, seq: seq, result: .failure(remote))
            }
            return .response(id: id, seq: seq, result: .success(try Self.json(object["payload"] ?? [String: Any]())))
        case "event":
            let seq = (object["seq"] as? NSNumber)?.intValue ?? 0
            guard let payload = object["payload"] as? [String: Any] else { return .unknown }
            if let event = try? RexEvent(envelope: payload) { return .event(seq: seq, event) }
            // One that cannot be read must not end the connection. It counts
            // as lost, which has its session read again.
            return .event(seq: seq, .dropped(
                eventType: payload["type"] as? String ?? "",
                sessionID: (payload["payload"] as? [String: Any])?["session_id"] as? String, blockID: nil))
        default:
            return .unknown
        }
    }

    fileprivate static func json(_ value: Any) throws -> Data {
        if value is NSNull { return Data("{}".utf8) }
        return try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }
}

/// A request envelope around an already encoded payload.
nonisolated enum RexRequest {
    static func encode(id: String, method: String, payload: Data?) -> Data {
        var data = Data(#"{"type":"request","id":"#.utf8)
        data.append(quoted(id))
        data.append(Data(#","method":"#.utf8))
        // A method can come from the server, for a call relayed elsewhere.
        data.append(quoted(method))
        if let payload {
            data.append(Data(#","payload":"#.utf8))
            data.append(payload)
        }
        data.append(Data("}".utf8))
        return data
    }

    private static func quoted(_ string: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: string, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
            ?? Data(#""""#.utf8)
    }
}

/// An event a block's creator defines, such as a terminal's bell.
nonisolated struct RexBlockEvent: Sendable {
    let blockID: String
    let creatorName: String?
    let name: String
    /// The event's fields as JSON; `{}` when it has none.
    let payload: Data

    func decode<T: Decodable>(_ type: T.Type) -> T? {
        try? Rex.decoder.decode(type, from: payload)
    }
}

nonisolated enum RexSessionEvent: Sendable {
    case activeWindowChanged(windowID: String?)
    var requiresViewRefresh: Bool {
        switch self {
        case .viewChanged, .blockAvailabilityChanged: true
        default: false
        }
    }

    case blockAvailabilityChanged
    case blockCreated(blockID: String)
    case blockClosed(blockID: String)
    case blockEvent(RexBlockEvent)
    case blockOwnerChanged(blockID: String, owner: String?, previous: String?, reason: String?)
    case viewChanged(revision: Int)
    case labelChanged(String)
    case windowCreated(windowID: String, label: String)
    case windowClosed(windowID: String)
    case windowLabelChanged(windowID: String, label: String)
    case unknown(String)
}

nonisolated struct RexPrompt: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        let id: String
        let title: String
        let subtitle: String?
        let icon: String?
        let detail: String?
        let selected: Bool?
    }
    let kind: String
    let title: String
    let placeholder: String?
    let value: String?
    let confirm: String?
    let multiple: Bool?
    let allowOther: Bool?
    let items: [Item]?
}

/// Another client asks this one to perform one of the actions it declared.
nonisolated struct RexPerformRequest: Sendable {
    let callID: String
    let action: String
    /// The arguments as a JSON object; nil when there are none.
    let args: Data?
    let origin: String?
    let sessionID: String?
    let blockID: String?
    let requesterName: String?

    /// One argument, when it is there and of the type asked for.
    func argument<T>(_ name: String, as type: T.Type = T.self) -> T? {
        guard let args, let object = try? JSONSerialization.boundedObject(with: args) as? [String: Any] else { return nil }
        return object[name] as? T
    }
}

/// An action this client started calls a method on another server it is
/// connected to; this client makes the call and reports back.
nonisolated struct RexCallRequest: Sendable {
    let callID: String
    /// The id this client gave the server in `client.action`'s servers.
    let server: String
    let method: String
    let args: Data?
}

nonisolated enum RexEvent: Sendable {
    case sessionCreated(RexSessionSummary)
    case sessionDestroyed(sessionID: String)
    case sessionMoved(sessionID: String, before: String?)
    case session(sessionID: String, RexSessionEvent)
    case creatorsChanged(Int)
    case statusChanged(pluginsGeneration: Int?)
    case keymapChanged
    case hostsChanged
    case promptRequested(callID: String, action: String?, prompt: RexPrompt, timeoutMs: Int)
    case promptEnded(callID: String)
    case performRequested(RexPerformRequest)
    case callRequested(RexCallRequest)
    /// An event was too large to send; re-read what it would have changed.
    case dropped(eventType: String, sessionID: String?, blockID: String?)
    case unknown(String)

    init(envelope: [String: Any]) throws {
        guard let type = envelope["type"] as? String else { throw RexError.malformed("event without a type") }
        let fields = envelope["payload"] as? [String: Any] ?? [:]
        func string(_ key: String) -> String? { fields[key] as? String }
        switch type {
        case "session_created":
            guard let session = fields["session"] as? [String: Any] else { self = .unknown(type); return }
            self = .sessionCreated(try Rex.decoder.decode(RexSessionSummary.self, from: RexInbound.json(session)))
        case "session_destroyed":
            guard let id = string("session_id") else { self = .unknown(type); return }
            self = .sessionDestroyed(sessionID: id)
        case "session_moved":
            guard let id = string("session_id") else { self = .unknown(type); return }
            self = .sessionMoved(sessionID: id, before: string("before_session_id"))
        case "session_event":
            guard let id = string("session_id"), let inner = fields["event"] as? [String: Any],
                  let innerType = inner["type"] as? String else { self = .unknown(type); return }
            self = .session(sessionID: id, try Self.sessionEvent(innerType, inner["payload"] as? [String: Any] ?? [:]))
        case "block_creators_changed":
            self = .creatorsChanged((fields["generation"] as? NSNumber)?.intValue ?? 0)
        case "network_plugins_changed":
            // This event is independent of the block-plugin generation.
            self = .statusChanged(pluginsGeneration: nil)
        case "plugins_changed":
            self = .statusChanged(pluginsGeneration: (fields["generation"] as? NSNumber)?.intValue)
        case "keymap_changed":
            self = .keymapChanged
        case "hosts_changed":
            self = .hostsChanged
        case "client_prompt_requested":
            guard let callID = string("call_id"), let prompt = fields["prompt"] as? [String: Any] else {
                self = .unknown(type); return
            }
            self = .promptRequested(
                callID: callID,
                action: string("action"),
                prompt: try Rex.decoder.decode(RexPrompt.self, from: RexInbound.json(prompt)),
                timeoutMs: (fields["timeout_ms"] as? NSNumber)?.intValue ?? 0
            )
        case "client_prompt_ended":
            guard let callID = string("call_id") else { self = .unknown(type); return }
            self = .promptEnded(callID: callID)
        case "client_perform_requested":
            guard let callID = string("call_id"), let action = string("action") else { self = .unknown(type); return }
            let requester = (fields["requester"] as? [String: Any])?["info"] as? [String: Any]
            self = .performRequested(RexPerformRequest(
                callID: callID,
                action: action,
                args: try fields["args"].map(RexInbound.json),
                origin: string("origin"),
                sessionID: string("session_id"),
                blockID: string("block_id"),
                requesterName: (requester?["label"] as? String) ?? (requester?["name"] as? String)
            ))
        case "client_call_requested":
            guard let callID = string("call_id") else { self = .unknown(type); return }
            self = .callRequested(RexCallRequest(
                callID: callID,
                server: string("server") ?? "",
                method: string("method") ?? "",
                args: try fields["args"].map(RexInbound.json)
            ))
        case "event_dropped":
            self = .dropped(eventType: string("event_type") ?? "", sessionID: string("session_id"), blockID: string("block_id"))
        default:
            self = .unknown(type)
        }
    }

    private static func sessionEvent(_ type: String, _ fields: [String: Any]) throws -> RexSessionEvent {
        func string(_ key: String) -> String? { fields[key] as? String }
        switch type {
        case "active_window_changed":
            return .activeWindowChanged(windowID: string("window_id"))
        case "block_availability_changed", "creator_changed":
            return .blockAvailabilityChanged
        case "block_created":
            guard let id = string("block_id") else { return .unknown(type) }
            return .blockCreated(blockID: id)
        case "block_closed":
            guard let id = string("block_id") else { return .unknown(type) }
            return .blockClosed(blockID: id)
        case "block_event":
            guard let id = string("block_id"), let name = string("name") else { return .unknown(type) }
            return .blockEvent(RexBlockEvent(
                blockID: id,
                creatorName: string("creator_name"),
                name: name,
                payload: try RexInbound.json(fields["payload"] ?? [String: Any]())
            ))
        case "block_owner_changed":
            guard let id = string("block_id") else { return .unknown(type) }
            return .blockOwnerChanged(blockID: id, owner: string("owner"), previous: string("previous"), reason: string("reason"))
        case "session_view_changed":
            guard let revision = (fields["revision"] as? NSNumber)?.intValue else { return .unknown(type) }
            return .viewChanged(revision: revision)
        case "session_label_changed":
            return .labelChanged(string("label") ?? "")
        case "window_created":
            guard let id = string("window_id") else { return .unknown(type) }
            return .windowCreated(windowID: id, label: string("label") ?? "")
        case "window_closed":
            guard let id = string("window_id") else { return .unknown(type) }
            return .windowClosed(windowID: id)
        case "window_label_changed":
            guard let id = string("window_id") else { return .unknown(type) }
            return .windowLabelChanged(windowID: id, label: string("label") ?? "")
        default:
            return .unknown(type)
        }
    }
}
