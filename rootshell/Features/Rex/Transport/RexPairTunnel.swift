//
//  RexPairTunnel.swift
//  rootshell
//
//  The encrypted tunnel to a server this device is paired with, or is
//  asking to pair with. The server is named by its address alone (keys and
//  relays), so there is no account and no directory in between. The tunnel
//  runs in the Go runtime; this is the only file that calls it.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

#if !CHINA_BUILD

import Foundation
#if targetEnvironment(macCatalyst)
@preconcurrency import TrzszSSH
#else
@preconcurrency import TsshKit
#endif

actor RexPairTunnel {
    /// The server's HTTP API, and the pairing exchange for a new device.
    nonisolated static let apiPort = 80

    nonisolated struct GoError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private nonisolated static let queue = DispatchQueue(
        label: "com.rootshell.rex.tunnel", qos: .userInitiated, attributes: .concurrent)

    nonisolated static var isSupported: Bool { IosbridgePairTunnelSupported() }

    /// A new identity for this device, to be kept for one server.
    nonisolated static func newDeviceKey() throws -> Data {
        var error: NSError?
        guard let key = IosbridgePairTunnelNewDeviceKey(&error) else {
            throw GoError(message: error?.localizedDescription ?? "no device key")
        }
        return key
    }

    /// How the server lists the device that holds `deviceKey`.
    nonisolated static func deviceID(for deviceKey: Data) -> String? {
        var error: NSError?
        let id = IosbridgePairTunnelDeviceID(deviceKey, &error)
        return error == nil && !id.isEmpty ? id : nil
    }

    /// The relays an address names, in the server's order of preference.
    /// Throws when the text is not an address.
    nonisolated static func relayNumbers(in address: String) throws -> [Int] {
        var error: NSError?
        let json = IosbridgePairTunnelRelayNumbers(address, &error)
        if let error { throw GoError(message: error.localizedDescription) }
        return try JSONDecoder().decode([Int].self, from: Data(json.utf8))
    }

    private let address: String
    private let deviceKey: Data
    private let relays: [RexRelay]
    private var relayIndex = 0
    private var handle: Int64?
    private var hasConnected = false
    private var stopped = false

    private init(address: String, deviceKey: Data, relays: [RexRelay]) {
        self.address = address
        self.deviceKey = deviceKey
        self.relays = relays
    }

    /// Resolves the address's relays. Nothing reaches the server until the
    /// first `dial`.
    static func open(address: String, deviceKey: Data) async throws -> RexPairTunnel {
        let relays = try await RexRelayList.resolve(try relayNumbers(in: address))
        return RexPairTunnel(address: address, deviceKey: deviceKey, relays: relays)
    }

    /// A connection to a port inside the tunnel.
    func dial(port: Int = RexPairTunnel.apiPort, timeout: Duration = .seconds(20)) async throws -> any AsyncBytePipe {
        while true {
            guard !stopped else { throw RexError.closed }
            let index = relayIndex
            let handle = try startIfNeeded()
            do {
                let fd = try await Self.dial(handle: handle, port: port, timeout: timeout)
                hasConnected = true
                return FileDescriptorBytePipe(fd: fd)
            } catch {
                // A relay that has carried a connection stays; one that never
                // did gives way to the next the address names.
                guard !hasConnected, !stopped else { throw error }
                if relayIndex == index {
                    guard index + 1 < relays.count else { throw error }
                    stopCurrent()
                    relayIndex = index + 1
                }
            }
        }
    }

    /// Ends the tunnel and every connection dialed through it. Idempotent.
    func stop() {
        stopped = true
        stopCurrent()
    }

    private func startIfNeeded() throws -> Int64 {
        if let handle { return handle }
        let relay = try JSONEncoder().encode(relays[relayIndex])
        var started: Int64 = 0
        var error: NSError?
        guard IosbridgePairTunnelStart(address, deviceKey, String(decoding: relay, as: UTF8.self), &started, &error) else {
            throw GoError(message: error?.localizedDescription ?? "the tunnel did not start")
        }
        handle = started
        return started
    }

    private func stopCurrent() {
        guard let handle else { return }
        self.handle = nil
        Self.queue.async { IosbridgePairTunnelStop(handle) }
    }

    private nonisolated static func dial(handle: Int64, port: Int, timeout: Duration) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                var fd = -1
                var error: NSError?
                let (seconds, attoseconds) = timeout.components
                let milliseconds = Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
                if IosbridgePairTunnelDial(handle, port, milliseconds, &fd, &error) {
                    continuation.resume(returning: Int32(fd))
                } else {
                    continuation.resume(throwing: GoError(
                        message: error?.localizedDescription ?? "the server could not be reached"))
                }
            }
        }
    }
}

#endif
