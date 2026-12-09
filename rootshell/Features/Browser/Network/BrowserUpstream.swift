//
//  BrowserUpstream.swift
//  rootshell
//
//  Where a browser session's proxied connections are dialed: straight out
//  (optionally pinned to one network), over in-app Tailscale, through an
//  SSH or tssh profile's server, or through an open terminal's connection.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
@preconcurrency import Citadel
import NIOCore
import NIOPosix
import os

/// One way out for a session. Dials install the proxy's bridge themselves.
protocol BrowserUpstream: AnyObject, Sendable {
    /// For the connection log, e.g. "Cellular" or "via bastion".
    var label: String { get }
    func dial(host: String, port: Int, bridge: ChannelBridge) async throws -> Channel
    func close() async
    /// The addresses `host` has where this route resolves it, for routes
    /// whose server does the resolving; nil when it can't tell.
    func resolveRemotely(_ host: String) async -> [String]?
}

extension BrowserUpstream {
    func resolveRemotely(_ host: String) async -> [String]? { nil }
}

/// Asks a route's server what a name resolves to, so a name only the server
/// knows can be judged without leaking it to the local resolver.
nonisolated enum RemoteHostResolution {
    /// A lookup command for `host`, or nil when it isn't a plain DNS name
    /// (the name is spliced into a shell command, so nothing else gets in).
    static func command(for host: String) -> String? {
        let name = host.lowercased()
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard (1...253).contains(name.count), name.contains("."), !name.hasPrefix("-"), !name.hasPrefix("."),
              name.allSatisfy({ allowed.contains($0) }) else { return nil }
        // getent on Linux and the BSDs, dscacheutil on macOS, host elsewhere.
        return LoginShellCommand.runInPOSIXShell(
            "getent ahosts \(name) 2>/dev/null || dscacheutil -q host -a name \(name) 2>/dev/null || host \(name) 2>/dev/null")
    }

    /// Every IP literal in the lookup's output.
    static func addresses(in output: Data) -> [String] {
        String(decoding: output, as: UTF8.self)
            .split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map(String.init)
            .filter { IPAddressClass.parse($0) != nil }
    }
}

nonisolated enum BrowserUpstreamError {
    static func refused(_ message: String) -> SOCKS5DialError {
        SOCKS5DialError(status: SOCKS5Handler.replyNotAllowed, message: message)
    }

    static func unreachable(_ message: String) -> SOCKS5DialError {
        SOCKS5DialError(status: SOCKS5Handler.replyNetworkUnreachable, message: message)
    }
}

// MARK: - Refusing

/// A route that can't be used: every connection fails, none goes elsewhere.
nonisolated final class RefusingUpstream: BrowserUpstream {
    let label: String
    private let reason: String

    init(label: String, reason: String) {
        self.label = label
        self.reason = reason
    }

    func dial(host: String, port: Int, bridge: ChannelBridge) async throws -> Channel {
        throw BrowserUpstreamError.unreachable(reason)
    }

    func close() async {}
}

// MARK: - Direct

/// The system's routing, or one physical network. `.automatic` also routes
/// tailnet hosts over in-app Tailscale, as SSH connections do.
nonisolated final class DirectUpstream: BrowserUpstream {
    let path: BrowserNetworkPath
    let label: String

    init(path: BrowserNetworkPath) {
        self.path = path
        self.label = path.shortName
    }

    func dial(host: String, port: Int, bridge: ChannelBridge) async throws -> Channel {
        // Loopback never leaves the device, so a pin can't apply to it.
        let path = Self.isLoopback(host) ? .automatic : path
        let channel = try await MPTCPBootstrap.$requiredPath.withValue(path) {
            try await MPTCPBootstrap.$failsFast.withValue(true) {
                try await MPTCPBootstrap.connectPlainChannel(host: host, port: port, timeout: .seconds(15))
            }
        }
        return try await SOCKS5ProxyServer.attach(bridge, to: channel)
    }

    func close() async {}

    static func isLoopback(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return name == "localhost" || name.hasSuffix(".localhost") || name == "::1"
            || BrowserAddressInput.isIPv4Loopback(name)
    }
}

// MARK: - Tailnet

/// Only hosts in-app Tailscale reaches, or everything when an exit node is set.
nonisolated final class TailnetUpstream: BrowserUpstream {
    let label = "Tailscale"

    func dial(host: String, port: Int, bridge: ChannelBridge) async throws -> Channel {
        #if CHINA_BUILD
        throw BrowserUpstreamError.unreachable(String(localized: "Tailscale is not available in this build.", comment: "Browser route error"))
        #else
        let target: String
        if let ip = await TailnetDialer.route(host) {
            target = ip
        } else if TailnetRouting.shared.state.exitNode, TailnetGo.isRunning {
            target = host
        } else {
            throw BrowserUpstreamError.refused(String(localized: "\(host) is not on your tailnet.", comment: "Browser route error"))
        }
        let fd = try await TailnetGo.dialTCP(host: target, port: port, timeout: .seconds(15))
        do {
            return try await NIOPipeBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .channelInitializer { $0.pipeline.addHandler(bridge) }
                .takingOwnershipOfDescriptor(inputOutput: fd)
                .get()
        } catch {
            Darwin.close(fd)
            throw error
        }
        #endif
    }

    func close() async {}
}

// MARK: - SSH profile

/// A dedicated SSH connection to a profile's server; every page connection
/// is a direct-tcpip channel on it. Reconnects on the next dial after a drop.
actor SSHProfileUpstream: BrowserUpstream {
    nonisolated let label: String
    private let profileID: UUID
    private let firstHop: BrowserNetworkPath
    private let onHostKeyValidation: (@Sendable (HostKeyValidationRequest) async -> HostKeyValidationResult)?
    private var client: SSHClient?
    private var jumpClient: SSHClient?
    private var connecting: Task<SSHClient, Error>?
    private var closed = false

    init(profileID: UUID, label: String, firstHop: BrowserNetworkPath,
         onHostKeyValidation: (@Sendable (HostKeyValidationRequest) async -> HostKeyValidationResult)?) {
        self.profileID = profileID
        self.label = label
        self.firstHop = firstHop
        self.onHostKeyValidation = onHostKeyValidation
    }

    func dial(host: String, port: Int, bridge: ChannelBridge) async throws -> Channel {
        let client = try await connectedClient()
        do {
            return try await SOCKS5ProxyServer.directTCPIPDial(client: client)(host, port, bridge)
        } catch {
            // A dead connection: drop it so the next page connection reconnects.
            if !client.isConnected { await dropClient() }
            throw error
        }
    }

    func resolveRemotely(_ host: String) async -> [String]? {
        guard let command = RemoteHostResolution.command(for: host),
              let client = try? await connectedClient(),
              let output = try? await client.executeCommand(command) else { return nil }
        return RemoteHostResolution.addresses(in: Data(output.readableBytesView))
    }

    private func connectedClient() async throws -> SSHClient {
        guard !closed else { throw BrowserUpstreamError.unreachable("Route closed") }
        if let client, client.isConnected { return client }
        if let connecting { return try await connecting.value }
        let profileID = profileID, firstHop = firstHop, onHostKeyValidation = onHostKeyValidation
        let task = Task { () throws -> SSHClient in
            let pair = try await Self.connect(profileID: profileID, firstHop: firstHop, onHostKeyValidation: onHostKeyValidation)
            self.store(pair)
            return pair.client
        }
        connecting = task
        defer { connecting = nil }
        return try await task.value
    }

    private func store(_ pair: (client: SSHClient, jumpClient: SSHClient?)) {
        client = pair.client
        jumpClient = pair.jumpClient
    }

    @MainActor
    private static func connect(
        profileID: UUID, firstHop: BrowserNetworkPath,
        onHostKeyValidation: (@Sendable (HostKeyValidationRequest) async -> HostKeyValidationResult)?
    ) async throws -> (client: SSHClient, jumpClient: SSHClient?) {
        guard let profile = ConnectionProfileManager.shared.profile(for: profileID) else {
            throw BrowserUpstreamError.unreachable(String(localized: "The route's SSH profile no longer exists.", comment: "Browser route error"))
        }
        let resolved = try await RemoteScreenTransportFactory.resolveJumpSSHConfig(profile.sshConfig, profileID: profileID)
        return try await MPTCPBootstrap.$requiredPath.withValue(firstHop) {
            try await SSHConnectionHelper.connect(config: resolved, onHostKeyValidation: onHostKeyValidation)
        }
    }

    private func dropClient() async {
        let old = (client, jumpClient)
        client = nil
        jumpClient = nil
        try? await old.0?.close()
        try? await old.1?.close()
    }

    func close() async {
        closed = true
        connecting?.cancel()
        await dropClient()
    }
}

// MARK: - tssh profile

/// A dedicated headless tssh transport to a profile's server.
actor TSSHProfileUpstream: BrowserUpstream {
    nonisolated let label: String
    private let profileID: UUID
    private let onHostKeyValidation: (@Sendable (HostKeyValidationRequest) async -> HostKeyValidationResult)?
    private var ref: TSSHTransportRef?
    private var transport: TrzszGoTransport?
    private var connecting: Task<TSSHTransportRef, Error>?
    private var closed = false

    init(profileID: UUID, label: String,
         onHostKeyValidation: (@Sendable (HostKeyValidationRequest) async -> HostKeyValidationResult)?) {
        self.profileID = profileID
        self.label = label
        self.onHostKeyValidation = onHostKeyValidation
    }

    func dial(host: String, port: Int, bridge: ChannelBridge) async throws -> Channel {
        let ref = try await connectedRef()
        do {
            return try await TSSHStreamChannel.dial(on: ref)(host, port, bridge)
        } catch {
            // Only a dead transport is dropped: a closed port on one host
            // must not take every other page's streams with it.
            if let transport, await MainActor.run(body: { Self.isDead(transport.state) }) {
                await dropTransport()
            }
            throw error
        }
    }

    private static func isDead(_ state: TrzszGoTransport.State) -> Bool {
        switch state {
        case .disconnected, .failed: return true
        case .connecting, .connected, .reconnecting: return false
        }
    }

    func resolveRemotely(_ host: String) async -> [String]? {
        guard let command = RemoteHostResolution.command(for: host),
              let ref = try? await connectedRef(),
              let output = try? await TSSHCallGate.shared.runRemoteCommand(on: ref, command: command) else { return nil }
        return RemoteHostResolution.addresses(in: output)
    }

    private func connectedRef() async throws -> TSSHTransportRef {
        guard !closed else { throw BrowserUpstreamError.unreachable("Route closed") }
        if let ref { return ref }
        if let connecting { return try await connecting.value }
        let profileID = profileID, onHostKeyValidation = onHostKeyValidation
        let task = Task { () throws -> TSSHTransportRef in
            let up = try await Self.bringUp(profileID: profileID, onHostKeyValidation: onHostKeyValidation)
            self.store(up)
            return up.ref
        }
        connecting = task
        defer { connecting = nil }
        return try await task.value
    }

    private func store(_ up: (transport: TrzszGoTransport, ref: TSSHTransportRef)) {
        transport = up.transport
        ref = up.ref
    }

    @MainActor
    private static func bringUp(
        profileID: UUID,
        onHostKeyValidation: (@Sendable (HostKeyValidationRequest) async -> HostKeyValidationResult)?
    ) async throws -> (transport: TrzszGoTransport, ref: TSSHTransportRef) {
        guard let profile = ConnectionProfileManager.shared.profile(for: profileID) else {
            throw BrowserUpstreamError.unreachable(String(localized: "The route's tssh profile no longer exists.", comment: "Browser route error"))
        }
        let resolved = try await RemoteScreenTransportFactory.resolveJumpSSHConfig(profile.sshConfig, profileID: profileID)
        let transport = try await TrzszHeadlessConnector.connect(
            sshConfig: resolved,
            transportMode: profile.trzszTransportMode.resolved,
            udpPortMin: profile.trzszPortMin ?? TrzszConfig.preferredUDPPortMin,
            udpPortMax: profile.trzszPortMax ?? TrzszConfig.preferredUDPPortMax,
            mtu: profile.trzszMTU ?? 0,
            connectTimeoutSec: profile.trzszConnectTimeoutSec,
            serverPath: profile.trzszServerPath,
            displayName: "browser \(resolved.displayName)",
            onHostKeyValidation: onHostKeyValidation)
        guard let ref = transport.activeTransportRef else {
            transport.disconnect()
            throw BrowserUpstreamError.unreachable("tssh transport has no active handle")
        }
        return (transport, ref)
    }

    private func dropTransport() async {
        let old = transport
        transport = nil
        ref = nil
        if let old { await MainActor.run { old.disconnect() } }
    }

    func close() async {
        closed = true
        connecting?.cancel()
        await dropTransport()
    }
}

// MARK: - Live terminal session

/// Rides an open terminal's SSH, mosh or tssh connection. Looks the dial up
/// per connection, so a reconnected terminal keeps working.
nonisolated final class LiveSessionUpstream: BrowserUpstream {
    let label: String
    private let terminalUUID: UUID

    init(terminalUUID: UUID, label: String) {
        self.terminalUUID = terminalUUID
        self.label = label
    }

    func dial(host: String, port: Int, bridge: ChannelBridge) async throws -> Channel {
        let terminalUUID = terminalUUID
        guard let dial = await MainActor.run(body: { Self.tunnelDial(for: terminalUUID) }) else {
            throw BrowserUpstreamError.unreachable(String(localized: "The terminal this page rides is not connected.", comment: "Browser route error"))
        }
        return try await dial(host, port, bridge)
    }

    @MainActor
    static func tunnelDial(for terminalUUID: UUID) -> SOCKS5ProxyServer.Dial? {
        guard let terminal = terminal(withUUID: terminalUUID),
              let owner = TerminalConnectionOwner.resolve(for: terminal),
              let provider = owner.session as? AdHocForwardingProviding else { return nil }
        return provider.tunnelDial()
    }

    @MainActor
    static func terminal(withUUID uuid: UUID) -> Ghostty.TerminalView? {
        for model in TmuxWindowRegistry.allTabsModels() {
            for tab in model.tabs {
                if let terminal = tab.splitTree.terminalLeaves.first(where: { $0.uuid == uuid }) { return terminal }
            }
        }
        return nil
    }

    func close() async {}
}
