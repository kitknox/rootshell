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
    case localSocket(path: String?, kind: RexServerKind? = nil)
    /// A server this device is paired with. The id names its entry in
    /// `RexPairingStore`, which holds the secrets; this holds none.
    case paired(id: UUID, name: String)
    /// A server at its HTTPS address on a tailnet this device is on.
    case tailnet(url: URL)
    /// The server on a host a terminal pane is connected to, carried by
    /// that pane's connection. `key` tells hosts apart (user, host, port).
    case gateway(host: String, key: String, kind: RexServerKind? = nil, socketPath: String? = nil)

    var serverKind: RexServerKind {
        switch self {
        case .gateway(_, _, let kind, _): return kind ?? .rex
        case .localSocket(_, let kind): return kind ?? (self == .localRootplex ? .rootplex : .rex)
        case .tailnet, .paired: return .rex
        }
    }

    static var localRootplex: Self {
        let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] ?? NSHomeDirectory()
        return .localSocket(path: home + "/Library/Application Support/rootplex/server.sock")
    }

    static func local(kind: RexServerKind, socketPath: String?) -> Self {
        let standard: Self = kind == .rootplex ? .localRootplex : .localSocket(path: nil)
        guard let socketPath else { return standard }
        #if targetEnvironment(macCatalyst) || targetEnvironment(simulator)
        if kind == .rex, socketPath == RexLocalSocket.defaultPath { return standard }
        #endif
        if case .localSocket(let path, _) = standard, path == socketPath { return standard }
        return .localSocket(path: socketPath, kind: kind)
    }

    static func target(ssh: SSHConfig?, kind: RexServerKind, socketPath: String?) -> Self {
        guard let ssh else { return .local(kind: kind, socketPath: socketPath) }
        return .gateway(host: ssh.host, key: "\(ssh.username)@\(ssh.host):\(ssh.port)", kind: kind, socketPath: socketPath)
    }

    /// A nil local path is the fixed default socket. A nil gateway path
    /// requires resolving the CLI default, which may move between retries.
    var hasFixedSocket: Bool {
        switch self {
        case .localSocket: true
        case .gateway(_, _, _, let path): path != nil
        default: false
        }
    }

    /// A live instance can identify aliases, but only saved routes keep
    /// their socket through retry and restoration. Check both properties.
    func matches(_ target: Self, savedHost: Bool, targetSavedHost: Bool,
                 liveInstanceID: String? = nil, targetInstanceID: String? = nil) -> Bool {
        if savedHost || targetSavedHost {
            guard savedHost == targetSavedHost, hasFixedSocket, self == target else { return false }
        }
        if let liveInstanceID, !liveInstanceID.isEmpty, let targetInstanceID, !targetInstanceID.isEmpty {
            return liveInstanceID == targetInstanceID
        }
        guard serverKind == target.serverKind, storeKey == target.storeKey else { return false }
        if case .gateway(_, _, _, let current?) = self,
           case .gateway(_, _, _, let requested?) = target {
            return current == requested
        }
        return true
    }

    var displayName: String {
        switch self {
        case .localSocket:
            if serverKind == .rootplex { return "rootplex" }
            return String(localized: "This Mac", comment: "Name of a Rex server running on the same Mac")
        case .paired(_, let name):
            return name.isEmpty ? "Server" : name
        case .tailnet(let url):
            return Self.machineName(of: url) ?? "Server"
        case .gateway(let host, _, _, _):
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
    func kindLabel(for serverKind: RexServerKind, tssh: Bool) -> String {
        switch self {
        case .localSocket:
            if serverKind == .rootplex { return String(localized: "This Mac") }
            return String(localized: "Rex", comment: "Rex server on this machine")
        case .gateway:
            return tssh ? String(localized: "\(serverKind.name) over tssh") : String(localized: "\(serverKind.name) over SSH")
        case .tailnet:
            return String(localized: "\(serverKind.name) on tailnet")
        case .paired:
            return String(localized: "\(serverKind.name) paired")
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

    var isSocketRoute: Bool {
        switch self {
        case .localSocket, .gateway: return true
        case .paired, .tailnet: return false
        }
    }

    /// Identifies the server for what this device remembers about it.
    var storeKey: String {
        switch self {
        case .localSocket(let path, _): return "local:" + (path ?? "")
        case .paired(let id, _): return "paired:" + id.uuidString.lowercased()
        case .tailnet(let url): return "tailnet:" + (url.host ?? "").lowercased() + (url.port.map { ":\($0)" } ?? "")
        case .gateway(_, let key, _, _): return (serverKind == .rootplex ? "ssh:rootplex:" : "ssh:") + key
        }
    }

    /// One SSH login may carry separate daemons at different socket paths.
    /// Wait for discovery before enabling automatic joins for that route.
    var joinAllKey: String? {
        if case .gateway(_, _, _, let path) = self {
            return path.map { storeKey + ":" + $0 }
        }
        return storeKey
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
        case .localSocket(let path, _):
            #if targetEnvironment(macCatalyst) || targetEnvironment(simulator)
            return RexLocalSocket.transport(path: path ?? RexLocalSocket.defaultPath)
            #else
            throw RexError.refused(status: 0, message: String(
                localized: "A local server can only be reached on a Mac",
                comment: "Error when a Rex server on the same machine is chosen on a device that cannot have one"))
            #endif
        case .paired(let id, _):
            #if CHINA_BUILD
            throw RexError.refused(status: 0, message: String(
                localized: "Paired servers are not available in this build",
                comment: "Error when a paired Rex server is chosen in a build without the tunnel"))
            #else
            guard let server = RexPairingStore.server(id: id) else {
                throw RexPairingError.notPaired
            }
            let tunnel = try await RexPairTunnel.open(address: server.address, deviceKey: server.deviceKey)
            return RexPipeTransport(
                isRemote: true,
                dialLimitsItself: true,
                dial: { try await tunnel.dial() },
                onShutdown: { await tunnel.stop() }
            )
            #endif
        case .tailnet(let url):
            #if CHINA_BUILD
            throw RexError.refused(status: 0, message: String(
                localized: "Tailnet servers are not available in this build",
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

/// Session choices are local to this device and keyed like the connection.
nonisolated enum RexSessionStore {
    static func joinsAll(for serverKey: String) -> Bool {
        UserDefaults.standard.bool(forKey: "rexJoinAll." + serverKey)
    }

    static func setJoinsAll(_ enabled: Bool, for serverKey: String) {
        let key = "rexJoinAll." + serverKey
        if enabled { UserDefaults.standard.set(true, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    static func forget(_ serverKey: String) {
        setJoinsAll(false, for: serverKey)
        setSessionID(nil, for: serverKey)
    }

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
