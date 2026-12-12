//
//  RexEndpoint.swift
//  rootshell
//
//  Where a Rex server is and how this device reaches it.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import Network

nonisolated enum RexEndpoint: Codable, Hashable, Sendable {
    /// A server on this Mac, through its socket. Nil is the default path.
    case localSocket(path: String?)
    /// A server this device is paired with. The id names its entry in
    /// `RexPairingStore`, which holds the secrets; this holds none.
    case paired(id: UUID, name: String)
    /// A server at its HTTPS address on a tailnet this device is on.
    case tailnet(url: URL)
    /// The server on a host a terminal pane is connected to, carried by
    /// that pane's connection. `key` tells hosts apart (user, host, port).
    case gateway(host: String, key: String)

    static var localRootplex: Self {
        let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] ?? NSHomeDirectory()
        return .localSocket(path: home + "/Library/Application Support/rootplex/server.sock")
    }

    var displayName: String {
        switch self {
        case .localSocket:
            if self == .localRootplex { return "Rootplex" }
            return String(localized: "This Mac", comment: "Name of a Rex server running on the same Mac")
        case .paired(_, let name):
            return name.isEmpty ? "Rex" : name
        case .tailnet(let url):
            return Self.machineName(of: url) ?? "Rex"
        case .gateway(let host, _):
            return host
        }
    }

    /// The machine's own name: the rest of a DNS host is the tailnet's. An
    /// address stays whole.
    static func machineName(of url: URL) -> String? {
        guard let host = url.host, IPv4Address(host) == nil else { return url.host }
        return host.split(separator: ".").first.map(String.init)
    }

    /// How the server is reached, for a row that also names it.
    var kindLabel: String {
        switch self {
        case .localSocket:
            if self == .localRootplex { return String(localized: "This Mac") }
            return String(localized: "Rex", comment: "Rex server on this machine")
        case .gateway:
            return String(localized: "Rex over SSH", comment: "Rex server reached through an SSH connection")
        case .tailnet:
            return String(localized: "Rex on tailnet", comment: "Rex server reached at its tailnet address")
        case .paired:
            return String(localized: "Rex paired", comment: "Rex server this device is paired with")
        }
    }

    var symbolName: String {
        switch self {
        case .localSocket: return "desktopcomputer"
        case .gateway: return "terminal"
        case .tailnet: return "network"
        case .paired: return "qrcode"
        }
    }

    /// The server shares this machine's files and has no latency to hide.
    var isLocal: Bool {
        switch self {
        case .localSocket: return true
        case .paired, .tailnet, .gateway: return false
        }
    }

    /// Identifies the server for what this device remembers about it.
    var storeKey: String {
        switch self {
        case .localSocket(let path): return "local:" + (path ?? "")
        case .paired(let id, _): return "paired:" + id.uuidString.lowercased()
        case .tailnet(let url): return "tailnet:" + (url.host ?? "").lowercased() + (url.port.map { ":\($0)" } ?? "")
        case .gateway(_, let key): return "ssh:" + key
        }
    }

    /// Whether this build can reach the endpoint at all.
    var isAvailable: Bool {
        switch self {
        case .localSocket:
            #if targetEnvironment(macCatalyst) || targetEnvironment(simulator)
            return true
            #else
            return false
            #endif
        case .paired:
            #if CHINA_BUILD
            return false
            #else
            return RexPairTunnel.isSupported
            #endif
        case .tailnet:
            #if CHINA_BUILD
            return false
            #else
            return true
            #endif
        case .gateway:
            return true
        }
    }

    func makeTransport(gatewayUUID: UUID) async throws -> any RexTransport {
        switch self {
        case .localSocket(let path):
            #if targetEnvironment(macCatalyst) || targetEnvironment(simulator)
            return RexLocalSocket.transport(path: path ?? RexLocalSocket.defaultPath)
            #else
            throw RexError.refused(status: 0, message: String(
                localized: "A local Rex server can only be reached on a Mac",
                comment: "Error when a Rex server on the same machine is chosen on a device that cannot have one"))
            #endif
        case .paired(let id, _):
            #if CHINA_BUILD
            throw RexError.refused(status: 0, message: String(
                localized: "Paired Rex servers are not available in this build",
                comment: "Error when a paired Rex server is chosen in a build without the tunnel"))
            #else
            guard let server = RexPairingStore.server(id: id) else {
                throw RexPairingError.notPaired
            }
            let tunnel = try await RexPairTunnel.open(address: server.address, deviceKey: server.deviceKey)
            return RexPipeTransport(
                isRemote: true,
                dial: { try await tunnel.dial() },
                onShutdown: { await tunnel.stop() }
            )
            #endif
        case .tailnet(let url):
            #if CHINA_BUILD
            throw RexError.refused(status: 0, message: String(
                localized: "Tailnet Rex servers are not available in this build",
                comment: "Error when a tailnet Rex server is chosen in a build without tailnet support"))
            #else
            return RexTailnetTransport(base: url)
            #endif
        case .gateway:
            // Only the pane that holds the connection can open it.
            throw RexError.closed
        }
    }
}

/// The session last shown for each server, kept on this device only: it
/// changes with every attach and means nothing to another device's window.
nonisolated enum RexLastSessionStore {
    private static let defaultsKey = "rexLastSessionByServer"

    static func sessionID(for serverKey: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String])?[serverKey]
    }

    static func setSessionID(_ sessionID: String?, for serverKey: String) {
        var all = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        all[serverKey] = sessionID
        UserDefaults.standard.set(all, forKey: defaultsKey)
    }
}
