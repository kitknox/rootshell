//
//  MultiplexerLinkMonitor.swift
//  rootshell
//
//  Whether a multiplexer's control connection is answering. Panes projected
//  from it have no connection of their own, so they show this in their banner.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import UIKit

extension Notification.Name {
    /// Posted (object: gateway pane UUID) when `MultiplexerLinkMonitor.shown` changes.
    static let multiplexerLinkDidChange = Notification.Name("multiplexerLinkDidChange")
}

@MainActor
final class MultiplexerLinkMonitor {
    enum Problem: Equatable {
        /// A request is waiting for its answer.
        case unanswered
        /// The control connection is gone and is being opened again.
        case reconnecting
        /// No retry is coming.
        case failed
    }

    enum ProbeResult {
        /// Any reply, a refusal included.
        case answered
        /// No reply yet, but the request may still get through: ask again.
        case waiting
        /// The connection closed; whoever reopens it reports from here.
        case lost
    }

    /// A healthy link answers well inside this, even just after the app wakes.
    private static let grace: Duration = .milliseconds(1500)
    /// A link that goes quiet again this soon is unsteady: its banner then
    /// stays until answers have been steady, rather than blinking.
    private static let unsteadyWithin: Duration = .seconds(20)
    private static let steadyAfter: Duration = .seconds(4)

    private let gatewayUUID: UUID
    private let name: @MainActor () -> String
    private var problem: Problem?
    private var graceTask: Task<Void, Never>?
    private var steadyTask: Task<Void, Never>?
    private var clearedAt: ContinuousClock.Instant?
    /// The problem panes should show, once it has outlasted the grace.
    private(set) var shown: Problem?

    init(gatewayUUID: UUID, name: @escaping @MainActor () -> String) {
        self.gatewayUUID = gatewayUUID
        self.name = name
    }

    /// The link may be down. Shown only if nothing confirms it in time.
    /// `resuming` starts the grace over: one begun before the app was
    /// suspended would otherwise run out the moment it wakes.
    func suspect(_ problem: Problem, resuming: Bool = false) {
        self.problem = problem
        steadyTask?.cancel()
        steadyTask = nil
        if shown != nil {
            publish(problem)
            return
        }
        if resuming {
            graceTask?.cancel()
            graceTask = nil
        }
        guard graceTask == nil else { return }
        graceTask = Task { [weak self] in
            try? await Task.sleep(for: Self.grace)
            guard let self, !Task.isCancelled else { return }
            self.graceTask = nil
            // Every controller checks its link again on the way back.
            guard UIApplication.shared.applicationState != .background else { return }
            self.publish(self.problem)
        }
    }

    /// The app came back: a connection that died while it was suspended can
    /// look open for minutes, so ask for something and wait for the answer.
    /// `isCurrent` turns false once the connection asked about is replaced;
    /// `probe` bounds its own wait.
    func verify(
        isCurrent: @escaping @MainActor () -> Bool,
        probe: @escaping @MainActor () async -> ProbeResult
    ) {
        suspect(.unanswered, resuming: true)
        Task { [weak self] in
            while isCurrent(), UIApplication.shared.applicationState != .background {
                switch await probe() {
                case .waiting:
                    continue
                case .lost:
                    return
                case .answered:
                    if isCurrent() { self?.confirm() }
                    return
                }
            }
        }
    }

    /// The server answered, or there is no longer a link to watch.
    func confirm() {
        if shown == .unanswered, let clearedAt, clearedAt.duration(to: .now) < Self.unsteadyWithin {
            problem = nil
            guard steadyTask == nil else { return }
            steadyTask = Task { [weak self] in
                try? await Task.sleep(for: Self.steadyAfter)
                guard let self, !Task.isCancelled else { return }
                self.settle(nil)
            }
            return
        }
        settle(nil)
    }

    func fail() {
        settle(.failed)
    }

    /// The link is being discarded, so nothing could take a banner down later.
    func end() {
        settle(nil)
    }

    private func settle(_ problem: Problem?) {
        self.problem = problem
        graceTask?.cancel()
        graceTask = nil
        steadyTask?.cancel()
        steadyTask = nil
        if shown == .unanswered, problem == nil { clearedAt = .now }
        publish(problem)
    }

    private func publish(_ problem: Problem?) {
        guard shown != problem else { return }
        shown = problem
        NotificationCenter.default.post(name: .multiplexerLinkDidChange, object: gatewayUUID)
    }

    var banner: MoshRoamBannerState? {
        let message: String
        switch shown {
        case nil: return nil
        case .unanswered:
            message = String(localized: "Waiting for \(name())…", comment: "Pane banner: the multiplexer has not answered yet")
        case .reconnecting:
            message = String(localized: "Reconnecting to \(name())…", comment: "Pane banner: the multiplexer connection was lost")
        case .failed:
            message = String(localized: "Not connected to \(name())", comment: "Pane banner: the multiplexer connection failed")
        }
        return MoshRoamBannerState(
            message: message, secondsSinceContact: 0, holePunchInProgress: false,
            isTimeoutBanner: false, isReplyTimeout: false,
            indicator: shown == .failed ? .warning : .progress)
    }
}
