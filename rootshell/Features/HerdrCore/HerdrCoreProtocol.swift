//
//  HerdrCoreProtocol.swift
//  rootshell
//
//  JSON-RPC models for herdr-core (`hc`), from `schema/hc.openrpc.json` and
//  `schema/README.md` in the herdr-core repository. Field names follow the
//  wire, so the decoder needs no key strategy (which would also rewrite
//  label keys).
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum HerdrCore {

    /// Protocol generation this client speaks.
    static let generation = 1

    static let decoder = JSONDecoder()
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }()

    // MARK: - Envelopes

    struct Request<P: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let id: Int
        let method: String
        let params: P
    }

    struct EmptyParams: Codable, Sendable {}

    struct RPCErrorData: Codable, Sendable, Equatable {
        let kind: String?
        let hint: String?
    }

    struct RPCError: Codable, Sendable, Equatable {
        let code: Int
        let message: String
        let data: RPCErrorData?
    }

    /// Enough of any channel-0 message to route it.
    struct MessageHead: Decodable {
        let id: Int?
        let method: String?
        let error: RPCError?
    }

    struct Response<R: Decodable>: Decodable {
        let result: R
    }

    // MARK: - hello

    struct HelloParams: Encodable {
        let generation: Int
        let framed: Bool
    }

    struct CoreInfo: Codable, Sendable, Equatable {
        let id: String
        let name: String
    }

    struct HelloResult: Decodable, Sendable {
        let generation: Int
        let version: String
        let core: CoreInfo
        let framed: Bool
        let methods: [String]
        let features: [String]
        let keeps_running_after_logout: Bool?
    }

    // MARK: - Terminal

    struct Status: Codable, Sendable, Equatable {
        var state: String
        var app: String?
        var kind: String?
        var msg: String?
        var progress: Int?
        var title: String?
    }

    struct Foreground: Codable, Sendable, Equatable {
        var pid: Int
        var name: String
        var argv: [String]
        var cwd: String
    }

    struct Terminal: Codable, Sendable, Equatable {
        var address: String
        var name: String?
        var labels: [String: String]
        var argv: [String]
        var cwd: String
        var state: String
        var created_ms: Int64
        var screen: String
        var cols: Int
        var rows: Int
        var pid: Int?
        var parent: String?
        var template: String?
        var title: String?
        var identity: String?
        var keep: Bool?
        var foreground: Foreground?
        var status: Status?
        var records: [String: Status]?
        var reported: Bool?
        var status_ms: Int64?
        var turn: Int?
        var exit_code: Int?
        var signal: Int?
        var reason: String?
        var finished_ms: Int64?

        var isLive: Bool { state == "live" }

        /// Lost and waiting for its replacement shell (`keep` recovery).
        var isAwaitingRestart: Bool { isLive && pid == nil && reason != nil }

        /// `box` for `box/t7`; nil on the core we dialed.
        var machine: String? {
            guard let slash = address.lastIndex(of: "/") else { return nil }
            return String(address[..<slash])
        }

        var displayName: String {
            if let name, !name.isEmpty { return name }
            if let title, !title.isEmpty { return HerdrCore.shortTitle(title) }
            if let foreground, !foreground.name.isEmpty { return foreground.name }
            if let first = argv.first, !first.isEmpty { return (first as NSString).lastPathComponent }
            return address
        }

        /// The program as the user would recognize it: the foreground
        /// process, else the command it started with.
        var programName: String? {
            if let foreground, !foreground.name.isEmpty { return foreground.name }
            return argv.first.map { ($0 as NSString).lastPathComponent }
        }

        var workingDirectory: String {
            foreground?.cwd ?? cwd
        }

        var foregroundProgram: ForegroundProgram? {
            guard isLive, let foreground else { return nil }
            return ForegroundProgram(rawName: foreground.name, arguments: foreground.argv, source: .herdrCore)
        }
    }

    /// A title that is only a path, as shells set while idle, cut to its last
    /// folder. Titles with a space also say what is running and stay whole.
    static func shortTitle(_ title: String) -> String {
        guard title.hasPrefix("~/") || title.hasPrefix("/"), !title.contains(where: \.isWhitespace) else { return title }
        let folders = title.split(separator: "/")
        // `/tmp` is as short as it gets, and `/clear` is not a path.
        guard folders.count > 1, let last = folders.last else { return title }
        return String(last)
    }

    struct Display: Codable, Sendable, Equatable {
        var fg: String?
        var bg: String?
        var cursor: String?
        var cell: [Int]?
    }

    struct InitialSize: Codable, Sendable, Equatable {
        let cols: Int
        let rows: Int
    }

    // MARK: - Methods

    struct ListParams: Encodable {
        var all: Bool = false
    }

    struct ListResult: Decodable, Sendable {
        let terminals: [Terminal]
        let hidden_finished: Int
    }

    struct SubscribeParams: Encodable {}

    struct SubscribeResult: Decodable, Sendable {
        let seq: Int
        let terminals: [Terminal]
        let channel: UInt32?
    }

    struct AttachParams: Encodable {
        let terminal: String
        let cols: Int
        let rows: Int
        var history: Int?
        var display: Display?
        var resumed: Bool?
    }

    struct AttachResult: Decodable, Sendable {
        let channel: UInt32
        let terminal: Terminal
        /// Absent on cores without automatic input: send DATA.
        let automatic_input: Bool?
    }

    struct RunParams: Encodable {
        var argv: [String]?
        var cwd: String?
        var name: String?
        var size: InitialSize?
        var display: Display?
        var wait: Bool = false
        /// The core would otherwise make the gateway shell's own hc terminal
        /// (if any) the parent; a viewer-started terminal stands alone.
        var no_parent: Bool = true
        /// The machine to run on; nil is the core we dialed.
        var on: String?
        var labels: [String: String]?
        var keep: Bool?
    }

    struct DocumentParams: Encodable {
        let name: String
        var on: String?
    }

    struct DocumentResult<Value: Decodable>: Decodable {
        /// Nil when the document was never written, or was deleted.
        let value: Value?
    }

    struct Machine: Decodable, Sendable, Equatable {
        let id: String?
        let name: String
        let state: String
        /// A short-lived sandbox, which Herdr leaves out of its spaces.
        let temporary: Bool?

        var isConnected: Bool { state == "connected" }
    }

    struct MachineRoute: Sendable, Equatable {
        let name: String
        let id: String

        func matches(_ list: MachinesResult) -> Bool {
            list.machines.contains { $0.name == name && $0.id == id && $0.isConnected }
        }
    }

    struct MachinesResult: Decodable, Sendable {
        let machines: [Machine]
    }

    /// The public address is a display name. Route confirmed operations by
    /// permanent id so even a name change after validation can't redirect them.
    struct TerminalIdentity: Sendable, Equatable {
        let coreID: String
        let address: String
        let createdMilliseconds: Int64
        let isLive: Bool
        let route: MachineRoute?

        init?(coreID: String?, terminal: Terminal, machineID: String?, allowFinished: Bool = false) {
            guard let coreID, !coreID.isEmpty,
                  terminal.isLive || (allowFinished && terminal.state == "finished") else { return nil }
            isLive = terminal.isLive
            if let name = terminal.machine {
                guard let machineID, !machineID.isEmpty else { return nil }
                route = MachineRoute(name: name, id: machineID)
            } else {
                route = nil
            }
            self.coreID = coreID
            address = terminal.address
            createdMilliseconds = terminal.created_ms
        }

        var routedAddress: String {
            guard let route, let slash = address.lastIndex(of: "/") else { return address }
            return route.id + address[slash...]
        }

        func matches(coreID: String?, terminal: Terminal?, machineID: String?) -> Bool {
            guard let terminal else { return false }
            return self == TerminalIdentity(coreID: coreID, terminal: terminal, machineID: machineID, allowFinished: !isLive)
        }
    }

    enum TerminalAction: Sendable {
        case kill
        case keep(Bool)
        case remove

        func accepts(_ target: TerminalIdentity) -> Bool {
            switch self {
            case .kill, .keep: target.isLive
            case .remove: !target.isLive
            }
        }
    }

    struct TerminalTarget: Encodable {
        let terminal: String
    }

    struct KeepParams: Encodable {
        let terminal: String
        let keep: Bool
    }

    struct PutParams: Encodable {
        let terminal: String
        let name: String
        let data: String
    }

    struct PutResult: Decodable, Sendable {
        let path: String
        let bytes: Int
    }

    struct TemplateInfo: Decodable, Sendable, Equatable, Identifiable {
        let name: String
        let description: String
        let command: String
        let error: String?

        var id: String { name }
    }

    struct TemplatesResult: Decodable, Sendable {
        let templates: [TemplateInfo]
    }

    /// `{"reason":"exited","exit_code":0,"signal":null}` on an attach CLOSE.
    struct CloseReason: Decodable, Sendable, Equatable {
        let reason: String?
        let exit_code: Int?
        let signal: Int?
    }

    // MARK: - Events

    enum Notification: Sendable {
        case event(Event)
        case heartbeat(seq: Int)
        case missed(seq: Int, terminals: [Terminal])
    }

    struct Event: Sendable {
        let seq: Int
        let terminal: String?
        /// The added machine a document event comes from; nil for the core we dialed.
        var machine: String?
        let change: EventChange
    }

    enum EventChange: Sendable {
        case created(Terminal)
        case restarted(Terminal)
        case lost(Ended)
        case finished(Ended)
        case removed
        case keep(Bool)
        case status(StatusUpdate)
        case turn(Int)
        case title(String)
        case labels([String: String], record: Terminal?)
        case size(cols: Int, rows: Int)
        case foreground(Foreground?)
        /// A document changed; its content has to be read again.
        case document(name: String?)
        case unknown(String)
    }

    struct Ended: Decodable, Sendable, Equatable {
        let reason: String?
        let exit_code: Int?
        let signal: Int?
        let finished_ms: Int64?
    }

    /// Present-but-null clears a field; absent keeps it.
    struct StatusUpdate: Decodable, Sendable, Equatable {
        let hasStatus: Bool
        let hasStatusMs: Bool
        let status: Status?
        let records: [String: Status]?
        let reported: Bool?
        let status_ms: Int64?

        enum CodingKeys: String, CodingKey { case status, records, reported, status_ms }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            hasStatus = container.contains(.status)
            hasStatusMs = container.contains(.status_ms)
            status = try container.decodeIfPresent(Status.self, forKey: .status)
            records = try container.decodeIfPresent([String: Status].self, forKey: .records)
            reported = try container.decodeIfPresent(Bool.self, forKey: .reported)
            status_ms = try container.decodeIfPresent(Int64.self, forKey: .status_ms)
        }
    }

    private struct NotificationHead: Decodable {
        let method: String
    }

    private struct Params<P: Decodable>: Decodable {
        let params: P
    }

    private struct EventHead: Decodable {
        let seq: Int
        let type: String
        let terminal: String?
        let machine: String?
    }

    private struct EventData<D: Decodable>: Decodable {
        let data: D
    }

    private struct SeqOnly: Decodable {
        let seq: Int
    }

    private struct MissedParams: Decodable {
        let seq: Int
        let terminals: [Terminal]
    }

    private struct DocumentData: Decodable { let name: String }
    private struct KeepData: Decodable { let keep: Bool }
    private struct TurnData: Decodable { let turn: Int }
    private struct TitleData: Decodable { let title: String }
    private struct LabelsData: Decodable {
        let labels: [String: String]
        let record: Terminal?
    }
    private struct SizeData: Decodable {
        let cols: Int
        let rows: Int
    }

    /// Decodes one id-less channel-0 message. Nil for methods this client
    /// does not follow.
    static func decodeNotification(_ json: Data) throws -> Notification? {
        let head = try decoder.decode(NotificationHead.self, from: json)
        switch head.method {
        case "heartbeat":
            return .heartbeat(seq: try decoder.decode(Params<SeqOnly>.self, from: json).params.seq)
        case "missed":
            let missed = try decoder.decode(Params<MissedParams>.self, from: json).params
            return .missed(seq: missed.seq, terminals: missed.terminals)
        case "event":
            return .event(try decodeEvent(json))
        default:
            return nil
        }
    }

    private static func decodeEvent(_ json: Data) throws -> Event {
        let head = try decoder.decode(Params<EventHead>.self, from: json).params
        func data<D: Decodable>(_ type: D.Type) throws -> D {
            try decoder.decode(Params<EventData<D>>.self, from: json).params.data
        }
        let change: EventChange
        switch head.type {
        case "created": change = .created(try data(Terminal.self))
        case "restarted": change = .restarted(try data(Terminal.self))
        case "lost": change = .lost(try data(Ended.self))
        case "finished": change = .finished(try data(Ended.self))
        case "removed": change = .removed
        case "keep": change = .keep(try data(KeepData.self).keep)
        case "status": change = .status(try data(StatusUpdate.self))
        case "turn": change = .turn(try data(TurnData.self).turn)
        case "title": change = .title(try data(TitleData.self).title)
        case "labels":
            let labels = try data(LabelsData.self)
            change = .labels(labels.labels, record: labels.record)
        case "size":
            let size = try data(SizeData.self)
            change = .size(cols: size.cols, rows: size.rows)
        case "foreground": change = .foreground(try data(Foreground?.self))
        case "doc": change = .document(name: try? data(DocumentData.self).name)
        default: change = .unknown(head.type)
        }
        return Event(seq: head.seq, terminal: head.terminal, machine: head.machine, change: change)
    }

    // MARK: - Errors

    /// Stable error kinds the client acts on.
    enum ErrorKind: String {
        case notFound = "not_found"
        case unavailable
        case needsUpdate = "needs_update"
        case incompatible
        case unsupportedGeneration = "unsupported_generation"
        case finished
        case needsFramed = "needs_framed"
    }
}

/// A core may reuse addresses after a reset. Match the server and the
/// terminal incarnation before reopening a live terminal.
nonisolated struct SerializableHerdrCoreSelection: Codable, Equatable, Sendable {
    let gatewayTerminalUUID: UUID
    let coreID: String
    let address: String
    let createdMilliseconds: Int64

    func matches(core: String, terminal: HerdrCore.Terminal?) -> Bool {
        guard !coreID.isEmpty, coreID == core, let terminal, terminal.isLive else { return false }
        return terminal.address == address && terminal.created_ms == createdMilliseconds
    }
}
