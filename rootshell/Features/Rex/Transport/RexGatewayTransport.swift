//
//  RexGatewayTransport.swift
//  rootshell
//
//  Reaching the Rex server on the host a terminal pane is already connected
//  to. The host says where its server listens; every WebSocket is then a
//  stream-local channel to that socket on the pane's own SSH or tssh
//  connection, so nothing is opened, forwarded or authenticated again.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

@MainActor
enum RexGatewayTransport {

    struct NotRunning: LocalizedError {
        let errorDescription: String?
    }

    /// Asks the host behind `gateway` about its server over an exec channel
    /// beside the shell; nothing is typed into the pane.
    static func locate(on gateway: Ghostty.TerminalView, autostart: Bool, kind: RexServerKind) async throws -> RexServerLocation.Answered {
        guard RemoteExecProbe.canProbe(gateway) else { throw RemoteExecProbe.ProbeError.notConnected }
        let (command, nonce) = RexServerLocation.command(
            autostart: autostart, pathPrefix: SSHConfig.remoteExecPathPrefix, kind: kind)
        let output = try await RemoteExecProbe.run(command, on: gateway, timeout: autostart ? 12 : 6)
        guard let answer = RexServerLocation.parse(output, nonce: nonce) else {
            throw RexError.malformed("the host's answer about its server")
        }
        return answer
    }

    /// The transport for the server on `gateway`'s host. With `autostart`
    /// a server that is installed and not running is started first.
    static func resolvePath(for gateway: Ghostty.TerminalView, autostart: Bool, kind: RexServerKind) async throws -> String {
        let location: RexServerLocation
        switch try await locate(on: gateway, autostart: autostart, kind: kind) {
        case .server(let found):
            location = found
        case .notInstalled:
            throw RexError.incompatible(String(
                localized: "\(kind.name) is not installed on this host.", comment: "Rex over SSH: no rex command on the host"))
        case .notRunning:
            throw NotRunning(errorDescription: autostart
                ? String(localized: "The \(kind.name) server on this host did not start.",
                         comment: "Rex over SSH: server unavailable")
                : String(localized: "The \(kind.name) server on this host is no longer running.",
                         comment: "Rex over SSH: the server stopped while connected"))
        }
        return location.socketPath
    }

    static func make(for gateway: Ghostty.TerminalView, path: String) throws -> any RexTransport {
        // A local shell's host is this machine: its socket is right here.
        if gateway.connectionConfig.underlyingSSHConfig == nil {
            #if targetEnvironment(macCatalyst) || targetEnvironment(simulator)
            return RexLocalSocket.transport(path: path)
            #else
            throw RemoteExecProbe.ProbeError.unsupportedSession
            #endif
        }
        var transport = RexPipeTransport(isRemote: true, socketPath: path, dial: { [weak gateway] in
            guard let gateway else { throw RexError.closed }
            return try await RemoteExecProbe.openUnixSocket(path, on: gateway)
        })
        if gateway.connectionConfig.isTrzsz {
            // tssh keeps a stream through an outage and fails it only when
            // its transport is rebuilt; a time limit would cut it short.
            transport.silenceLimit = nil
            transport.openTimeout = nil
            transport.pingInterval = 45
        } else if gateway.session is CitadelSSHSession {
            // `RexGatewayWatch` tells a lost connection from a stuck stream.
            transport.silenceLimit = nil
            transport.pingInterval = 15
        }
        return transport
    }
}
