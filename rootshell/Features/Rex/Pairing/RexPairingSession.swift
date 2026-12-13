//
//  RexPairingSession.swift
//  rootshell
//
//  One attempt to pair this device with a server from a pairing link: open
//  the tunnel, ask, show the code, wait for the server's owner, and keep
//  the pairing on this device once allowed.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

#if !CHINA_BUILD

import Foundation
import Observation

@MainActor
@Observable
final class RexPairingSession {
    enum Phase: Equatable {
        case idle
        /// Reaching the server through its relay.
        case connecting
        /// Asked; the owner checks this code against the server's.
        case waiting(code: String)
        case paired(RexEndpoint)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var serverName = ""

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var tunnel: RexPairTunnel?
    /// Marks the attempt a late callback belongs to.
    @ObservationIgnored private var attempt = 0

    /// A pairing link is good for five minutes; past that nothing answers.
    private static let limit: Duration = .seconds(330)

    func start(_ link: RexPairingLink, deviceName: String) {
        cancel()
        attempt += 1
        let attempt = self.attempt
        serverName = link.serverName
        phase = .connecting
        task = Task { [weak self] in
            await self?.run(link, deviceName: deviceName, attempt: attempt)
        }
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: Self.limit)
            guard !Task.isCancelled, let self, self.attempt == attempt else { return }
            self.abandon()
            self.phase = .failed(RexPairingError.timedOut.errorDescription ?? "")
        }
    }

    /// Gives up, telling the server when it was asked. Safe at any time.
    func cancel() {
        guard task != nil else { return }
        abandon()
        phase = .idle
    }

    func reset() {
        cancel()
        phase = .idle
    }

    /// Stops the attempt. Ending the tunnel is what unblocks a request the
    /// server is still holding.
    private func abandon() {
        attempt += 1
        task?.cancel()
        task = nil
        watchdog?.cancel()
        watchdog = nil
        guard let tunnel else { return }
        self.tunnel = nil
        let asked: Bool
        if case .waiting = phase { asked = true } else { asked = false }
        Task.detached {
            if asked { await RexPairingExchange.withdraw(dial: { try await tunnel.dial() }) }
            await tunnel.stop()
        }
    }

    private func run(_ link: RexPairingLink, deviceName: String, attempt: Int) async {
        do {
            let deviceKey = try RexPairTunnel.newDeviceKey()
            let tunnel = try await RexPairTunnel.open(address: link.address, deviceKey: deviceKey)
            guard self.attempt == attempt else {
                await tunnel.stop()
                return
            }
            self.tunnel = tunnel
            let dial: RexPairingExchange.Dial = { try await tunnel.dial() }
            let code = try await RexPairingExchange.ask(token: link.token, deviceName: deviceName, dial: dial)
            guard self.attempt == attempt else { return }
            if !code.isEmpty { phase = .waiting(code: code) }
            try await RexPairingExchange.waitUntilAllowed(dial: dial)
            guard self.attempt == attempt else { return }

            // Pairing the same server again replaces its entry.
            let known = RexPairingStore.servers().first { $0.address == link.address }
            let server = RexPairedServer(
                id: known?.id ?? UUID(),
                name: link.serverName.isEmpty ? "Server" : link.serverName,
                address: link.address,
                deviceKey: deviceKey,
                pairedAt: Date()
            )
            try RexPairingStore.save(server)
            watchdog?.cancel()
            watchdog = nil
            task = nil
            self.tunnel = nil
            await tunnel.stop()
            phase = .paired(.paired(id: server.id, name: server.name))
        } catch {
            guard self.attempt == attempt else { return }
            abandon()
            phase = .failed((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
    }
}

#endif
