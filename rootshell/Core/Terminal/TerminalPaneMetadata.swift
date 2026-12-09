//
//  TerminalPaneMetadata.swift
//  rootshell
//
//  Pure-Swift, GhosttyKit-free helpers composed by TerminalPaneState so core
//  state policies can be compiled and unit-tested directly in rootshellTests.
//

import Foundation
import Observation

/// Tracks one-shot shell command echoes and transient title-suppression windows.
struct TerminalCommandEchoGate {
    static let commandEchoTitleWindow: TimeInterval = 2
    static let commandEchoMatchPrefix = 16

    /// A shell title emitted as an echo of an attach command typed by the app.
    var pendingCommandEcho: (command: String, until: Date)?

    /// Deadline for suppressing titles from a briefly exposed fallback shell.
    var titleSuppressedUntil: Date?

    /// Consumes a matching, one-shot command echo.
    mutating func consumesCommandEcho(_ title: String, now: Date = Date()) -> Bool {
        guard let echo = pendingCommandEcho else { return false }
        guard now < echo.until else {
            pendingCommandEcho = nil
            return false
        }
        let reported = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reported.isEmpty else { return false }
        // Shell integrations may truncate or decorate command titles.
        let needle = String(echo.command.prefix(Self.commandEchoMatchPrefix))
        guard needle.count >= Self.commandEchoMatchPrefix else {
            guard reported == echo.command else { return false }
            pendingCommandEcho = nil
            return true
        }
        guard reported.contains(needle) else { return false }
        pendingCommandEcho = nil
        return true
    }

    mutating func suppressesTitleUpdate(now: Date = Date()) -> Bool {
        guard let until = titleSuppressedUntil else { return false }
        guard now < until else {
            titleSuppressedUntil = nil
            return false
        }
        return true
    }
}

/// Deduplicated, per-target MRU working-directory history (capped at 12 entries).
struct TerminalWorkingDirectoryHistory {
    private(set) var latest: String?
    private var entries: [(target: String, directory: String)] = []

    mutating func record(_ directory: String, targetKey: String) {
        let previous = latest
        latest = directory
        guard directory.hasPrefix("/"), directory != previous else { return }
        entries.removeAll { $0.target == targetKey && $0.directory == directory }
        entries.insert((targetKey, directory), at: 0)
        if entries.count > 12 {
            entries.removeLast()
        }
    }

    /// Folders the shell has reported on `targetKey`, newest first.
    func recentDirectories(forTargetKey targetKey: String) -> [String] {
        entries.compactMap { $0.target == targetKey ? $0.directory : nil }
    }
}

/// Caches the latest session value while backgrounded or in a quiet window,
/// then replays differences into the live `@Observable` value on foreground return.
struct TerminalBackgroundedCache<Value: Equatable> {
    enum ApplyOutcome: Equatable {
        case deferred
        case suppressedByQuietWindow
        case unchanged
        case updated(Value)
    }

    enum ReplayOutcome: Equatable {
        case unchanged
        case updated(Value)
    }

    var cached: Value

    init(initial: Value) {
        self.cached = initial
    }

    mutating func receive(
        _ newValue: Value,
        currentLive: @autoclosure () -> Value,
        isBackgrounded: Bool,
        inQuietWindow: Bool = false,
        allowLiveMutation: Bool = true
    ) -> ApplyOutcome {
        cached = newValue
        guard !isBackgrounded else { return .deferred }
        guard !inQuietWindow else { return .suppressedByQuietWindow }
        guard allowLiveMutation, currentLive() != newValue else { return .unchanged }
        return .updated(newValue)
    }

    func replay(
        currentLive: @autoclosure () -> Value,
        allowReplay: Bool = true
    ) -> ReplayOutcome {
        guard allowReplay, cached != currentLive() else { return .unchanged }
        return .updated(cached)
    }
}

/// Ensures at most one pending `withObservationTracking` registration exists
/// per target object without retaining the observed object.
@MainActor
final class WeakObservationTracker {
    private let armedTargets = NSHashTable<AnyObject>.weakObjects()

    /// Returns `true` and records `target` if it does not already have a pending registration.
    func tryArm(_ target: AnyObject) -> Bool {
        guard !armedTargets.contains(target) else { return false }
        armedTargets.add(target)
        return true
    }

    func disarm(_ target: AnyObject) {
        armedTargets.remove(target)
    }
}

/// Observable progress-report container that resets its staleness timer and
/// notifies `onAssigned` on every heartbeat while only emitting `@Observable`
/// mutations when the value actually changes.
@MainActor
@Observable
final class TerminalDeduplicatedProgressBox<Report: Equatable> {
    @ObservationIgnored private var _value: Report? = nil
    @ObservationIgnored private var expirationTimer: Timer?
    @ObservationIgnored var onAssigned: (@MainActor () -> Void)?
    @ObservationIgnored var expirationInterval: TimeInterval

    init(expirationInterval: TimeInterval = 15.0) {
        self.expirationInterval = expirationInterval
    }

    deinit {
        expirationTimer?.invalidate()
    }

    var value: Report? {
        get {
            access(keyPath: \.value)
            return _value
        }
        set {
            expirationTimer?.invalidate()
            expirationTimer = nil

            if _value != newValue {
                withMutation(keyPath: \.value) {
                    _value = newValue
                }
            }

            if newValue != nil {
                expirationTimer = Timer.scheduledTimer(
                    withTimeInterval: expirationInterval,
                    repeats: false
                ) { [weak self] _ in
                    // Timer fires on the run loop that scheduled it (main).
                    MainActor.assumeIsolated {
                        self?.value = nil
                    }
                }
            }

            onAssigned?()
        }
    }

    func tearDown() {
        expirationTimer?.invalidate()
        expirationTimer = nil
        value = nil
        onAssigned = nil
    }
}

/// Leading-and-trailing throttle with bounded scroll deferral for live
/// `@Observable` title publications (`TabModel.title`, `PanePresentationState.title`).
/// Keeps steady-state spinner churn at <= 5 Hz while holding mid-flick updates
/// until scrolling settles (or every `maxScrollDeferral` during continuous scrolls).
nonisolated struct TerminalTitlePublicationThrottle {
    enum Decision: Equatable {
        case noop
        case publishNow(String)
        case scheduleAfter(TimeInterval)
    }

    let minimumInterval: TimeInterval
    let maxScrollDeferral: TimeInterval

    private(set) var lastPublishedUptime: TimeInterval?
    private(set) var pendingValue: String?
    private(set) var scrollDeferralStartUptime: TimeInterval?

    var hasPendingValue: Bool { pendingValue != nil }

    init(minimumInterval: TimeInterval = 0.2, maxScrollDeferral: TimeInterval = 0.4) {
        self.minimumInterval = minimumInterval
        self.maxScrollDeferral = maxScrollDeferral
    }

    mutating func submit(
        _ candidate: String,
        currentPublished: String,
        now: TimeInterval,
        isScrolling: Bool
    ) -> Decision {
        if candidate == currentPublished {
            if pendingValue != nil {
                pendingValue = nil
                scrollDeferralStartUptime = nil
            }
            return .noop
        }

        pendingValue = candidate

        let rateReadyUptime = lastPublishedUptime.map { $0 + minimumInterval } ?? now
        let scrollReadyUptime: TimeInterval
        if isScrolling {
            let start = scrollDeferralStartUptime ?? now
            scrollDeferralStartUptime = start
            scrollReadyUptime = start + maxScrollDeferral
        } else {
            scrollDeferralStartUptime = nil
            scrollReadyUptime = now
        }

        let targetUptime = max(rateReadyUptime, scrollReadyUptime)
        if now + 0.001 >= targetUptime {
            pendingValue = nil
            lastPublishedUptime = now
            scrollDeferralStartUptime = isScrolling ? now : nil
            return .publishNow(candidate)
        }
        return .scheduleAfter(targetUptime - now)
    }

    mutating func pollDue(
        currentPublished: String,
        now: TimeInterval,
        isScrolling: Bool
    ) -> Decision {
        guard let candidate = pendingValue else {
            scrollDeferralStartUptime = nil
            return .noop
        }
        return submit(candidate, currentPublished: currentPublished, now: now, isScrolling: isScrolling)
    }

    mutating func recordImmediatePublication(at now: TimeInterval) {
        pendingValue = nil
        scrollDeferralStartUptime = nil
        lastPublishedUptime = now
    }

    mutating func holdForBackground(_ candidate: String, currentPublished: String) {
        if candidate == currentPublished {
            pendingValue = nil
            scrollDeferralStartUptime = nil
        } else {
            pendingValue = candidate
        }
    }

    mutating func noteScrollingEnded() {
        scrollDeferralStartUptime = nil
    }

    mutating func reset() {
        pendingValue = nil
        scrollDeferralStartUptime = nil
        lastPublishedUptime = nil
    }
}
