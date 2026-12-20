//
//  RexConnectionInfo.swift
//  rootshell
//
//  Transport-independent connection metadata for a Rex server connection.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated struct RexConnectionInfo: Sendable {
    let gatewayID: UUID
    let controllerID: UUID?
    let endpoint: RexEndpoint?
    let sessionID: String?
    /// Nil for a pane: its window is looked up live, since blocks move.
    let windowID: String?
    let blockID: String?
    let openedAt: Date
    var serverKind: RexServerKind = .rex
}

nonisolated struct RexConnectionSnapshot: Sendable {
    let server: Server
    let client: Client
    let session: Session?
    let window: Window?
    let pane: Pane?
    let updatedAt: Date

    struct Server: Sendable {
        let name: String
        let reachedVia: String
        let address: String?
        let socketPath: String?
        let version: String?
        let wireProtocol: String?
        let apiRevision: Int?
        let apiServerRevision: Int?
        let status: RexServerStatus?
        let features: [String]?
        let sessions: Int
    }

    struct Client: Sendable {
        let state: String
        let isActive: Bool
        let clientID: String?
        let resumed: Bool?
        let connectedAt: Date?
        let attachedSessions: Int
        let isRemote: Bool?
    }

    struct Session: Sendable {
        let id: String
        let label: String?
        let windows: Int
    }

    struct Window: Sendable {
        let id: String
        let label: String?
        let tiledPanes: Int
        let floatingPanes: Int
        let isZoomed: Bool
    }

    struct Pane: Sendable {
        let id: String
        let label: String?
        let flavor: String?
        let host: String?
        let layerID: String
        /// "This client", "Another client", or nil when nobody sizes it.
        let owner: String?
        let columns: Int?
        let rows: Int?
        /// Another client's grid pins the pane.
        let isPinned: Bool
        let workingDirectory: String?
        let isStreamLive: Bool
        let isFocused: Bool
        let isFloating: Bool
    }
}

nonisolated enum RexConnectionInfoError: Error, LocalizedError {
    case unavailable
    case ended

    var errorDescription: String? {
        switch self {
        case .unavailable: return String(localized: "The connection is unavailable.",
                                         comment: "Connection Info: no Rex connection for this pane")
        case .ended: return String(localized: "This connection has ended.",
                                   comment: "Connection Info: the Rex connection was closed")
        }
    }
}
