//
//  RexController+ConnectionInfo.swift
//  rootshell
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

extension RexController {
    /// The transport beneath this connection: the gateway pane's own, when a
    /// terminal carries it. Other endpoints are described by the Rex layer.
    var gatewayConnectionInfo: ConnectionInfo? {
        guard let gatewayTerminal else { return nil }
        return .gateway(of: gatewayTerminal.session)
    }

    /// Rex layer over the gateway's transport for the Connection Info sheet.
    func connectionInfo(sessionID: String? = nil, windowID: String? = nil, blockID: String? = nil) -> ConnectionInfo {
        .rex(RexConnectionInfo(
            gatewayID: gatewayUUID,
            controllerID: connectionInfoID,
            endpoint: endpoint,
            sessionID: sessionID,
            windowID: windowID,
            blockID: blockID,
            openedAt: Date(), serverKind: serverKind
        ), transport: gatewayConnectionInfo)
    }

    /// Resolves through the registry so an ended connection still yields a
    /// request the sheet can report on.
    static func connectionInfo(gatewayUUID: UUID, sessionID: String?, windowID: String?) -> ConnectionInfo {
        if let controller = controller(forGateway: gatewayUUID) {
            return controller.connectionInfo(sessionID: sessionID, windowID: windowID)
        }
        return .rex(RexConnectionInfo(
            gatewayID: gatewayUUID, controllerID: nil, endpoint: nil,
            sessionID: sessionID, windowID: windowID, blockID: nil, openedAt: Date()
        ), transport: nil)
    }

    /// Built from the controller's live model; no server round trip.
    func connectionSnapshot(for request: RexConnectionInfo) throws -> RexConnectionSnapshot {
        guard !didEnd, request.controllerID == nil || request.controllerID == connectionInfoID else {
            throw RexConnectionInfoError.ended
        }
        let welcome = channel?.welcome
        let server = RexConnectionSnapshot.Server(
            name: serverName,
            reachedVia: kindLabel,
            address: endpointAddress,
            socketPath: transport?.socketPath,
            version: serverVersion,
            wireProtocol: welcome?.protocol,
            apiRevision: welcome?.apiRevision,
            apiServerRevision: welcome?.apiServerRevision,
            status: serverStatus,
            features: welcome?.features?.sorted(),
            sessions: sessions.count)
        let client = RexConnectionSnapshot.Client(
            state: stateDescription,
            isActive: isActive,
            clientID: clientID,
            resumed: welcome?.client?.resumed,
            connectedAt: controlOpenedAt,
            attachedSessions: attachedSessionIDs.count,
            isRemote: transport?.isRemote)

        let sessionID = request.sessionID
        let view = sessionID.flatMap { views[$0] }
        let session = sessionID.map { id in
            RexConnectionSnapshot.Session(
                id: id,
                label: view?.label ?? sessions.first { $0.sessionId == id }?.label,
                windows: view?.windows.count ?? windowCounts[id] ?? 0)
        }
        let window = request.windowID.flatMap { id in view?.windows.first { $0.windowId == id } }
            ?? request.blockID.flatMap { block in
                view?.windows.first { $0.layers.contains { $0.blocks.contains { $0.blockId == block } } }
            }
        return RexConnectionSnapshot(
            server: server,
            client: client,
            session: session,
            window: window.map(windowSnapshot),
            pane: request.blockID.flatMap { block in window.flatMap { paneSnapshot(block, in: $0) } },
            updatedAt: Date())
    }

    private var endpointAddress: String? {
        switch endpoint {
        case .localSocket: return nil
        case .paired: return nil
        case .tailnet(let url): return url.absoluteString
        case .gateway(_, let key, _, _): return key
        }
    }

    private var stateDescription: String {
        switch phase {
        case .connecting: return String(localized: "Connecting", comment: "Rex connection state")
        case .connected: return String(localized: "Connected", comment: "Rex connection state")
        case .reconnecting(let reason):
            return String(localized: "Reconnecting · \(reason)", comment: "Rex connection state, with why")
        case .failed(let message):
            return String(localized: "Failed · \(message)", comment: "Rex connection state, with why")
        }
    }

    private func windowSnapshot(_ window: RexWindow) -> RexConnectionSnapshot.Window {
        let tiled = window.layers.filter(\.isTiled).reduce(0) { $0 + $1.blocks.count }
        let all = window.layers.reduce(0) { $0 + $1.blocks.count }
        return RexConnectionSnapshot.Window(
            id: window.windowId,
            label: window.label,
            tiledPanes: tiled,
            floatingPanes: all - tiled,
            isZoomed: window.zoomedBlockId != nil || window.tiledZoomedBlockId != nil)
    }

    private func paneSnapshot(_ blockID: String, in window: RexWindow) -> RexConnectionSnapshot.Pane? {
        guard let layer = window.layers.first(where: { $0.blocks.contains { $0.blockId == blockID } }),
              let block = layer.blocks.first(where: { $0.blockId == blockID }) else { return nil }
        let session = paneSessions[blockID]
        let pinned = paneViews[blockID]?.herdrTargetGrid
        let grid = pinned ?? session?.ownGrid
        let owner: String? = blockOwners[blockID].map {
            $0 == clientID
                ? String(localized: "This client", comment: "Rex: this device sizes the pane")
                : String(localized: "Another client", comment: "Rex: another device sizes the pane")
        }
        return RexConnectionSnapshot.Pane(
            id: blockID,
            label: block.label,
            flavor: block.flavor,
            host: block.host,
            layerID: layer.layerId,
            owner: owner,
            columns: grid?.cols,
            rows: grid?.rows,
            isPinned: pinned != nil,
            workingDirectory: paneViews[blockID]?.rexWorkingDirectory ?? blockDirectories[blockID],
            isStreamLive: session?.isStreamLive ?? false,
            isFocused: window.focusedBlockId == blockID,
            isFloating: !layer.isTiled)
    }
}
