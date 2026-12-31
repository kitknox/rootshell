//
//  TailnetGo.swift
//  rootshell
//
//  Swift→Go calls for the in-app Tailscale engine, which lives in the
//  TrzszSSH Go runtime. Like TSSHCallGate, this is the only file that calls
//  the Iosbridge Tailnet* functions; blocking calls run off the caller.
//

#if !CHINA_BUILD

import Foundation
import os
#if CHINA_BUILD || targetEnvironment(macCatalyst)
@preconcurrency import TrzszSSH
#else
@preconcurrency import TsshKit
#endif

nonisolated enum TailnetGo {
    struct GoError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        /// A socket reset never finished; the engine needs a restart.
        var isResetStuck: Bool { message == IosbridgeTailnetResetStuck }
    }

    struct PingResult: Decodable, Sendable {
        var ip: String?
        var nodeName: String?
        var latencyMs: Double?
        var endpoint: String?
        var derp: String?
        var error: String?
    }

    /// Counts for rootshell's own tailnet connections since the engine started.
    struct Traffic: Decodable, Sendable {
        let bytesIn: Int64
        let bytesOut: Int64
        let activeTCPConnections: Int
        let activeUDPConnections: Int
        let totalConnections: Int64
    }

    private static let queue = DispatchQueue(
        label: "com.rootshell.tailnet.go",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private static func run<T: Sendable>(on queue: DispatchQueue = Self.queue, _ work: @Sendable @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    private static func check(_ ok: Bool, _ error: NSError?) throws {
        guard ok else { throw GoError(message: error?.localizedDescription ?? "Tailscale call failed") }
    }

    static var isSupported: Bool { IosbridgeTailnetSupported() }

    /// Where the engine logs; nil discards. Cheap.
    static func setLogger(_ logger: TailnetGoLogger?) {
        IosbridgeTailnetSetLogger(logger)
    }

    /// Up and signed in; cheap (no network).
    static var isRunning: Bool { IosbridgeTailnetRunning() }

    static func start(configJSON: String, store: TailnetGoStateStore, callback: TailnetGoCallback) async throws {
        try await run {
            var error: NSError?
            try check(IosbridgeTailnetStart(configJSON, store, callback, &error), error)
        }
    }

    static func stop() async {
        _ = try? await run { IosbridgeTailnetStop() }
    }

    static func login() async throws {
        try await run {
            var error: NSError?
            try check(IosbridgeTailnetLogin(&error), error)
        }
    }

    static func logout() async throws {
        try await run {
            var error: NSError?
            try check(IosbridgeTailnetLogout(&error), error)
        }
    }

    static func status() async -> TailnetStatus? {
        let json = (try? await run { IosbridgeTailnetStatus() }) ?? ""
        return try? JSONDecoder().decode(TailnetStatus.self, from: Data(json.utf8))
    }

    /// Answers a `TailnetQuery` with its reply's JSON.
    static func query(_ query: TailnetQuery) async -> Data {
        let json = query.json
        return Data(((try? await run { IosbridgeTailnetQuery(json) }) ?? "").utf8)
    }

    static func setPrefs(json: String) async throws {
        try await run {
            var error: NSError?
            try check(IosbridgeTailnetSetPrefs(json, &error), error)
        }
    }

    /// The tailnet address for host, or nil when the OS should reach it.
    /// Blocks for a DNS lookup at most; call off the main thread.
    static func resolveBlocking(_ host: String) -> String? {
        let ip = IosbridgeTailnetResolve(host)
        return ip.isEmpty ? nil : ip
    }

    static func resolve(_ host: String) async -> String? {
        (try? await run { resolveBlocking(host) }) ?? nil
    }

    /// A connected stream socket to host:port over the tailnet. The caller
    /// owns the descriptor.
    static func dialTCP(host: String, port: Int, timeout: Duration) async throws -> Int32 {
        try await run {
            var fd = -1
            var error: NSError?
            try check(IosbridgeTailnetDialTCP(host, port, timeout.milliseconds, &fd, &error), error)
            return Int32(fd)
        }
    }

    /// A stream pinned to one exit node, without changing the app's preferences.
    static func dialExitTCP(nodeID: String, host: String, port: Int, timeout: Duration) async throws -> Int32 {
        try await run {
            var fd = -1
            var error: NSError?
            try check(IosbridgeTailnetDialExitTCP(nodeID, host, port, timeout.milliseconds, &fd, &error), error)
            return Int32(fd)
        }
    }

    /// A connected datagram socket for a UDP flow to host:remotePort. A
    /// non-zero localPort binds that port on this node.
    static func dialUDP(host: String, remotePort: Int, localPort: Int = 0, timeout: Duration = .seconds(10)) async throws -> Int32 {
        try await run {
            var fd = -1
            var error: NSError?
            try check(IosbridgeTailnetDialUDP(host, remotePort, localPort, timeout.milliseconds, &fd, &error), error)
            return Int32(fd)
        }
    }

    #if !targetEnvironment(macCatalyst)
    enum PingEvent: Sendable {
        case started
        case completed(PingResult, at: TimeInterval)
    }

    static func ping(host: String, waitTime: TimeInterval, deadline: ICMPDeadline) -> AsyncStream<PingEvent> {
        AsyncStream { events in
            // Only a probe still waiting for the queue can be ended by this timer.
            // Once admitted, Go enforces the budget and its return time decides -t.
            let pending = OSAllocatedUnfairLock(initialState: true)
            @Sendable func claimPending() -> Bool {
                pending.withLock { pending in
                    defer { pending = false }
                    return pending
                }
            }
            let timer = deadline.onExpiry {
                if claimPending() { events.finish() }
            }
            events.onTermination = { _ in timer?.cancel() }
            queue.async {
                defer { events.finish() }
                guard claimPending() else { return }
                timer?.cancel()
                guard let timeoutMs = deadline.bridgeTimeoutMilliseconds(waitTime: waitTime, now: ICMPProbe.continuousNow),
                      case .enqueued = events.yield(.started) else { return }
                let json = IosbridgeTailnetPing(host, timeoutMs)
                let completedAt = ICMPProbe.continuousNow
                let result = (try? JSONDecoder().decode(PingResult.self, from: Data(json.utf8)))
                    ?? PingResult(error: "Tailscale ping failed")
                events.yield(.completed(result, at: completedAt))
            }
        }
    }
    #endif

    // Serialize the entire check/rebind/publish sequence across shell workers,
    // foreground recovery and Rex, including when Go returns a cached port.
    private static let proxyQueue = DispatchQueue(label: "com.rootshell.tailnet.proxy", qos: .userInitiated)

    private static func checkedProxy() throws -> TailnetProxyListener {
        // A failed Rex check must also leave the next command due for a retry.
        TailnetRouting.shared.update { $0.shellProxy.invalidate() }
        let generation = TailnetRouting.shared.state.shellProxy.generation
        let listener = try TailnetProxyListener.ensureRunning {
            var error: NSError?
            let json = IosbridgeTailnetProxyStart(&error)
            if let error { throw GoError(message: error.localizedDescription) }
            return try JSONDecoder().decode(TailnetProxyListener.self, from: Data(json.utf8))
        } stop: {
            TailnetInAppEngine.debugLog("loopback proxy unreachable, replacing listener")
            IosbridgeTailnetProxyStop()
        }
        // Rex and the shell share one listener, including after a rebind.
        TailnetRouting.shared.update { $0.shellProxy.publish(listener, generation: generation) }
        return listener
    }

    static func startProxy() async throws -> TailnetProxyListener {
        try await run(on: proxyQueue) { try checkedProxy() }
    }

    static func updateShellProxy() async {
        await withCheckedContinuation { continuation in
            proxyQueue.async {
                let proxy = TailnetRouting.shared.state.shellProxy
                if proxy.enabled && isSupported {
                    if proxy.needsCheck() { refreshShellProxy() }
                } else {
                    IosbridgeTailnetProxyStop()
                }
                continuation.resume()
            }
        }
    }

    /// Called on the command worker before ios_system reads the environment.
    /// A fresh shell can be the first user of the listener after suspension.
    static func prepareShellProxy() {
        guard TailnetRouting.shared.state.shellProxy.enabled else { return }
        proxyQueue.sync {
            guard TailnetRouting.shared.state.shellProxy.needsCheck(), isSupported else { return }
            refreshShellProxy()
        }
    }

    private static let proxyLogger = Logger(subsystem: "com.rootshell", category: "TailnetInApp")

    private static func refreshShellProxy() {
        do {
            _ = try checkedProxy()
        } catch {
            // Retain the previous proxy on transient failure instead of silently
            // sending traffic directly. The next command retries the check.
            proxyLogger.error("Tailscale shell proxy failed: \(error.localizedDescription, privacy: .public)")
            TailnetInAppEngine.debugLog("shell proxy failed: \(error.localizedDescription)")
        }
    }

    /// The physical interface carrying the network, "" when offline. Cheap.
    static func defaultInterfaceChanged(_ name: String) {
        IosbridgeTailnetDefaultInterfaceChanged(name)
    }

    /// Nil when the engine isn't running. Cheap (no network).
    static func traffic() -> Traffic? {
        try? JSONDecoder().decode(Traffic.self, from: Data(IosbridgeTailnetTraffic().utf8))
    }

    /// Replaces the engine's UDP sockets, which iOS may reclaim while the app
    /// is suspended, and renews what expired in the time away. Open tailnet
    /// connections survive.
    static func resetSockets(away: Duration) async throws {
        try await run {
            var error: NSError?
            try check(IosbridgeTailnetResetSockets(Int64(away.milliseconds), &error), error)
        }
    }
}

private extension Duration {
    nonisolated var milliseconds: Int {
        Int(components.seconds) * 1000 + Int(components.attoseconds / 1_000_000_000_000_000)
    }
}

/// Node state for the in-app engine: the same keychain items the iOS VPN
/// extension uses, so both modes are one device.
nonisolated final class TailnetGoStateStore: NSObject, IosbridgeTailnetStateStoreProtocol, @unchecked Sendable {
    func readState(_ key: String?) throws -> Data {
        try TailnetKeychainState.read(key ?? "")
    }

    func writeState(_ key: String?, value: Data?) throws {
        try TailnetKeychainState.write(key ?? "", value ?? Data())
    }
}

/// Engine log lines, written to the VPN connection debug log.
nonisolated final class TailnetGoLogger: NSObject, IosbridgeTailnetLoggerProtocol, @unchecked Sendable {
    func onTailnetLog(_ line: String?) {
        guard let line else { return }
        VPNConnectionDebugLogger.shared.log("tailscale", line)
    }
}

/// Status pushes from Go, delivered on Go's goroutine threads.
nonisolated final class TailnetGoCallback: NSObject, IosbridgeTailnetCallbackProtocol, @unchecked Sendable {
    private let onStatus: @Sendable (TailnetStatus) -> Void

    init(onStatus: @escaping @Sendable (TailnetStatus) -> Void) {
        self.onStatus = onStatus
    }

    func onTailnetState(_ statusJSON: String?) {
        guard let statusJSON,
              let status = try? JSONDecoder().decode(TailnetStatus.self, from: Data(statusJSON.utf8)) else { return }
        onStatus(status)
    }
}

#endif
