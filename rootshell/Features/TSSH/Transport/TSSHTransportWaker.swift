//
//  TSSHTransportWaker.swift
//  rootshell
//
//  Tells tssh connections that the app came back or the network changed. By
//  themselves they notice a dead path only when their own timers run out.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Combine
import UIKit

@MainActor
final class TSSHTransportWaker {
    static let shared = TSSHTransportWaker()

    /// Posted with every wake, for a retry that is waiting out its backoff.
    static let didWakeNotification = Notification.Name("TSSHTransportWakerDidWake")

    /// Counts the wakes, so a retry can tell that one came during its attempt.
    private(set) var generation: UInt64 = 0

    private var networkChanges: AnyCancellable?

    /// Call before connecting; only the first call does anything.
    func start() {
        guard networkChanges == nil else { return }
        let network = NetworkReachabilityMonitor.shared
        networkChanges = network.connectivityRestored
            .merge(with: network.networkPathUpdated, network.connectionTypeChanged.map { _ in })
            .sink { [weak self] in self?.wake(pathChanged: true) }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.wake(pathChanged: false) }
        }
        #if !CHINA_BUILD
        // In-app Tailscale was suspended too, and comes back a moment later. Not
        // a wake for everyone: it could cut another connection's attempt short.
        NotificationCenter.default.addObserver(
            forName: TailnetInAppEngine.didBecomeRunningNotification, object: nil, queue: .main
        ) { _ in
            TSSHCallGate.shared.wakeTransports(pathChanged: false, onTailnetOnly: true)
        }
        #endif
    }

    private func wake(pathChanged: Bool) {
        generation &+= 1
        TSSHCallGate.shared.wakeTransports(pathChanged: pathChanged)
        NotificationCenter.default.post(name: Self.didWakeNotification, object: nil)
    }
}
