//
//  ConnectionHealthMonitor.swift
//  rootshell
//
//  Monitors SSH connection health via keepalive requests
//

import Foundation
@preconcurrency import Citadel
import NIOCore

/// Monitors SSH connection health by sending periodic keepalive requests
/// and tracking RTT and packet loss statistics.
@MainActor
final class ConnectionHealthMonitor {

    // MARK: - Configuration

    /// Interval between keepalive pings in seconds (configurable)
    private var pingInterval: TimeInterval

    /// Rolling window size for packet loss calculation (scales with interval to maintain ~5 min history)
    private var windowSize: Int

    /// Timeout for individual ping responses in seconds
    private static let pingTimeout: TimeInterval = 10.0

    /// Calculate window size to maintain approximately 5 minutes of history
    private static func calculateWindowSize(for interval: TimeInterval) -> Int {
        let targetDuration: TimeInterval = 5 * 60 // 5 minutes
        return max(5, Int(targetDuration / interval))
    }

    // MARK: - Dependencies

    private weak var client: SSHClient?

    // MARK: - State

    private var pingTask: Task<Void, Never>?
    private var pingHistory: [PingResult] = []
    private var isRunning = false
    /// Currently active keepalive probe (within its 10s deadline). Overlapping
    /// callers (e.g. a periodic ping and a foreground/path-change `probeNow()`)
    /// await the same task and record its sample once instead of colliding.
    private var activeProbeTask: Task<PingResult, Never>?
    /// Monotonic ID for keepalive requests so completion and timeout races
    /// never leave a stale "stalled" flag behind after the request finished.
    private var nextKeepaliveRequestID: UInt64 = 0
    /// ID of the single Citadel keepalive request currently outstanding (if any).
    /// Set before calling `client.sendKeepalive()`, cleared only when that exact
    /// request finishes. On `TimeoutError` it is left intact until the parked
    /// request resolves, preventing unanswered keepalives from piling up.
    private var outstandingKeepaliveID: UInt64?

    /// Result of a single ping attempt
    private struct PingResult {
        let timestamp: Date
        /// RTT in milliseconds, nil if timeout/failure
        let rttMilliseconds: Double?

        var isSuccess: Bool { rttMilliseconds != nil }
    }

    // MARK: - Callbacks

    /// Called when health metrics are updated
    var onHealthUpdate: ((ConnectionHealth) -> Void)?

    // MARK: - Initialization

    init(client: SSHClient, pingInterval: TimeInterval = 15.0) {
        self.client = client
        self.pingInterval = pingInterval
        self.windowSize = Self.calculateWindowSize(for: pingInterval)
    }

    /// Update the ping interval and restart the monitoring loop
    func updateInterval(_ newInterval: TimeInterval) {
        guard newInterval != pingInterval else { return }

        pingInterval = newInterval
        windowSize = Self.calculateWindowSize(for: newInterval)

        // Clear history when interval changes to avoid mixing data from different intervals
        pingHistory.removeAll()

        // Restart the ping loop if running
        if isRunning {
            pingTask?.cancel()
            pingTask = Task { [weak self] in
                await self?.runPingLoop()
            }
        }
    }

    // MARK: - Public Methods

    /// Start the health monitoring loop
    func start() {
        guard !isRunning else { return }

        isRunning = true
        pingHistory.removeAll()

        pingTask = Task { [weak self] in
            await self?.runPingLoop()
        }
    }

    /// Stop the health monitoring loop
    func stop() {
        guard isRunning else { return }

        isRunning = false
        pingTask?.cancel()
        pingTask = nil
    }

    /// Reset the measurement window (e.g., after network change)
    func resetWindow() {
        pingHistory.removeAll()
        // Immediately publish empty/initial state
        onHealthUpdate?(.initial)
    }

    /// Immediately send a single keepalive probe (e.g. after a network path change or
    /// app foreground/wake) instead of waiting for the next periodic ping interval.
    /// If a periodic ping is already in flight, awaits that same probe rather than
    /// racing it or returning a false failure. Returns `true` if the peer responded.
    @discardableResult
    func probeNow() async -> Bool {
        guard isRunning, let client = client, client.isConnected else { return false }

        let result = await runCoalescedPing()
        return result.isSuccess
    }

    // MARK: - Private Methods

    private func runPingLoop() async {
        while isRunning && !Task.isCancelled {
            await sendPingAndUpdateHealth()

            // Wait for next interval
            do {
                try await Task.sleep(nanoseconds: UInt64(pingInterval * 1_000_000_000))
            } catch {
                // Task was cancelled
                break
            }
        }
    }

    private func sendPingAndUpdateHealth() async {
        guard let client = client, client.isConnected else { return }
        _ = await runCoalescedPing()
    }

    /// Runs a single keepalive probe (or joins one already in progress) and
    /// records/publishes the result exactly once.
    private func runCoalescedPing() async -> PingResult {
        if let existing = activeProbeTask {
            return await existing.value
        }

        let task = Task<PingResult, Never> { @MainActor [weak self] in
            guard let self else {
                return PingResult(timestamp: Date(), rttMilliseconds: nil)
            }
            let result = await self.sendKeepalive()
            self.activeProbeTask = nil
            if self.isRunning {
                self.recordResult(result)
                let health = self.calculateHealth()
                self.onHealthUpdate?(health)
            }
            return result
        }
        activeProbeTask = task
        return await task.value
    }

    private func sendKeepalive() async -> PingResult {
        guard let client = client else {
            return PingResult(timestamp: Date(), rttMilliseconds: nil)
        }

        // At most one outstanding Citadel keepalive per client. If an earlier
        // keepalive already timed out and is still parked on a blackholed socket,
        // report a timeout sample without piling another unanswered request onto it.
        if outstandingKeepaliveID != nil {
            return PingResult(timestamp: Date(), rttMilliseconds: nil)
        }

        nextKeepaliveRequestID &+= 1
        let requestID = nextKeepaliveRequestID
        outstandingKeepaliveID = requestID
        let startTime = DispatchTime.now()

        do {
            // Hard wall-clock timeout: Citadel's sendKeepalive() awaits an NIO
            // future that does not honor Swift Task cancellation, so a task-group
            // race would still park forever on a blackholed socket. withTimeout
            // completes the deadline independently of the SSH reply.
            try await withTimeout(seconds: Self.pingTimeout) { [weak self] in
                defer {
                    Task { @MainActor [weak self] in
                        if self?.outstandingKeepaliveID == requestID {
                            self?.outstandingKeepaliveID = nil
                        }
                    }
                }
                _ = try await client.sendKeepalive()
            }

            if outstandingKeepaliveID == requestID {
                outstandingKeepaliveID = nil
            }
            let rttMs = Self.calculateRTT(from: startTime)
            return PingResult(timestamp: Date(), rttMilliseconds: rttMs)

        } catch is CancellationError {
            if outstandingKeepaliveID == requestID {
                outstandingKeepaliveID = nil
            }
            return PingResult(timestamp: Date(), rttMilliseconds: nil)
        } catch is TimeoutError {
            // Leave `outstandingKeepaliveID` as-is: if the reply already finished at
            // the boundary, its defer already cleared it; if it's still parked, it
            // remains set until the reply completes.
            return PingResult(timestamp: Date(), rttMilliseconds: nil)
        } catch KeepaliveError.timeout {
            return PingResult(timestamp: Date(), rttMilliseconds: nil)
        } catch {
            if outstandingKeepaliveID == requestID {
                outstandingKeepaliveID = nil
            }
            // Check if this is a "request refused" error - this still proves connection is alive!
            // SSH servers are allowed to refuse unknown global requests, but the refusal
            // is itself a valid response that confirms the connection is working.
            // RouterOS answers SSH_MSG_UNIMPLEMENTED instead of refusing; same proof.
            let errorString = String(describing: error)
            if errorString.contains("globalRequestRefused") || errorString.contains("RequestRefused")
                || errorString.contains("remotePeerDoesNotSupportMessage") {
                let rttMs = Self.calculateRTT(from: startTime)
                return PingResult(timestamp: Date(), rttMilliseconds: rttMs)
            }

            return PingResult(timestamp: Date(), rttMilliseconds: nil)
        }
    }

    /// Calculate RTT in milliseconds from a start time
    private static func calculateRTT(from startTime: DispatchTime) -> Double {
        let endTime = DispatchTime.now()
        let rttNanoseconds = endTime.uptimeNanoseconds - startTime.uptimeNanoseconds
        return Double(rttNanoseconds) / 1_000_000.0  // Convert to milliseconds
    }

    private func recordResult(_ result: PingResult) {
        pingHistory.append(result)

        // Trim to window size
        if pingHistory.count > windowSize {
            pingHistory.removeFirst(pingHistory.count - windowSize)
        }
    }

    private func calculateHealth() -> ConnectionHealth {
        guard !pingHistory.isEmpty else {
            return .initial
        }

        let successful = pingHistory.filter { $0.isSuccess }
        let total = pingHistory.count

        // Calculate packet loss percentage
        let lossPercent = total > 0
            ? Double(total - successful.count) / Double(total) * 100.0
            : 0.0

        // Get most recent RTT (or average of last few successful pings)
        let recentRTT: Double?
        if let lastSuccess = successful.last {
            recentRTT = lastSuccess.rttMilliseconds
        } else {
            recentRTT = nil
        }

        // Convert internal PingResult to public PingSample for time series display
        let samples = pingHistory.map { PingSample(timestamp: $0.timestamp, rttMilliseconds: $0.rttMilliseconds) }

        return ConnectionHealth(
            rttMilliseconds: recentRTT,
            packetLossPercent: lossPercent,
            successfulPings: successful.count,
            totalPings: total,
            lastSuccessfulPing: successful.last?.timestamp,
            samples: samples
        )
    }

    // MARK: - Errors

    private enum KeepaliveError: Error {
        case timeout
    }

    // MARK: - Deinit

    nonisolated deinit {
        pingTask?.cancel()
    }
}
