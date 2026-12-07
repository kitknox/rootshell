//
//  RexController+Transfer.swift
//  rootshell
//
//  The file methods over this controller's connection.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

extension RexController {

    /// Throws while the server is not reachable.
    func fileTransfer() throws -> RexFileTransfer {
        guard isActive, let channel, let transport else {
            throw RexActionFailure.refused(String(localized: "rootshell is not connected to the Rex server"))
        }
        let isLocalSocket: Bool
        if case .localSocket = endpoint { isLocalSocket = true } else { isLocalSocket = false }
        return RexFileTransfer(
            channel: channel, transport: transport, serverKey: endpoint.storeKey,
            isLocalSocket: isLocalSocket, sessionID: attachedSessionIDs.first
        )
    }
}
