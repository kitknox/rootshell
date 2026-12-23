// ButterflyVisitState.swift
// rootshell
// Decides when butterflies come. Between visits nothing runs: no display link,
// no layers, no wing pictures, only a sleeping task.

import Combine
import Metal
import os
import QuartzCore
import UIKit

/// The pipelines and meshes, shared by every view showing butterflies and
/// built off the main thread.
@MainActor
enum ButterflyAssetStore {
    private static weak var cached: ButterflyAssets?
    private static var loading: Task<ButterflyAssets, Error>?

    static func load() async throws -> ButterflyAssets {
        if let cached { return cached }
        let task = loading ?? Task.detached(priority: .utility) {
            guard let device = MTLCreateSystemDefaultDevice() else { throw ButterflyFailure.missing("Metal device") }
            return try ButterflyAssets(device: device)
        }
        loading = task
        defer { loading = nil }
        let assets = try await task.value
        cached = assets
        return assets
    }
}

/// One view's visits. Each view keeps its own, so the settings preview's
/// frequent visits never reach the terminal.
@MainActor
public final class ButterflyVisitState: ObservableObject {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "Butterflies")

    // MARK: Visit Frequency

    public enum VisitFrequency: String, Codable, CaseIterable {
        case frequent
        case occasional
        case rare

        public var displayName: String {
            switch self {
            case .frequent: return String(localized: "Frequent", bundle: .module, comment: "Butterfly visit frequency: every 1-2 minutes")
            case .occasional: return String(localized: "Occasional", bundle: .module, comment: "Butterfly visit frequency: every 3-6 minutes")
            case .rare: return String(localized: "Rare", bundle: .module, comment: "Butterfly visit frequency: every 10-20 minutes")
            }
        }

        public var intervalDescription: String {
            switch self {
            case .frequent: return String(localized: "About every 1–2 minutes", bundle: .module, comment: "Caption for frequent butterfly visits")
            case .occasional: return String(localized: "About every 3–6 minutes", bundle: .module, comment: "Caption for occasional butterfly visits")
            case .rare: return String(localized: "About every 10–20 minutes", bundle: .module, comment: "Caption for rare butterfly visits")
            }
        }

        var intervalRange: ClosedRange<Double> {
            switch self {
            case .frequent: return 60...120
            case .occasional: return 180...360
            case .rare: return 600...1200
            }
        }

        /// Shorter first wait so the user sees something soon after enabling
        var firstVisitRange: ClosedRange<Double> {
            switch self {
            case .frequent: return 10...25
            case .occasional: return 15...45
            case .rare: return 30...90
            }
        }
    }

    // MARK: State

    private(set) var scene: ButterflyScene?
    /// The view drawing these visits. A rebuilt view takes over from the old one.
    weak var surface: ButterflySurfaceView?

    private weak var effect: ButterfliesEffect?
    private var previewMode = false
    private var hasStarted = false
    private var visitTask: Task<Void, Never>?
    private var configCancellable: AnyCancellable?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var lastFrequency = VisitFrequency.occasional
    private var lastColorMode = ButterfliesEffect.ColorMode.garden
    private var lastPalette = EffectThemeColors.defaults

    /// Reads the terminal's text; nil in previews, which have none behind them.
    private var tracker: (any EffectTextTracking)?
    /// Latched while visits wait for a mostly full screen to clear.
    private var coverageWaiting = false

    var viewSize = CGSize.zero
    var bottomInset: CGFloat = 0
    /// The view in global coordinates, for placing the terminal's text in it.
    var canvasFrameInGlobal = CGRect.zero {
        didSet { tracker?.canvasFrameInGlobal = canvasFrameInGlobal }
    }
    private var fraction = EffectSceneFraction()

    var isIdle: Bool { scene?.flock.isEmpty ?? true }

    public init() {}

    // MARK: Lifecycle

    func start(effect: ButterfliesEffect, previewMode: Bool) {
        guard !hasStarted else { return }
        hasStarted = true
        self.effect = effect
        self.previewMode = previewMode
        lastFrequency = effect.visitFrequency
        lastColorMode = effect.colorMode
        lastPalette = effect.themeColors
        if !previewMode {
            tracker = EffectEnvironment.makeTextTracker()
            tracker?.canvasFrameInGlobal = canvasFrameInGlobal
        }
        configCancellable = effect.configurationDidChange.sink { [weak self] in self?.configurationChanged() }

        // Long SSH sessions keep the app running in the background, where
        // visits would have no screen to draw to.
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endVisit() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.hasStarted, self.isIdle else { return }
                    self.scheduleNextVisit()
                }
            },
        ]
        if isIdle { scheduleNextVisit(first: true) }
    }

    func stop(preservingVisit: Bool = false) {
        if preservingVisit { visitTask?.cancel(); visitTask = nil } else { endVisit() }
        configCancellable = nil
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        lifecycleObservers = []
        hasStarted = false
        tracker = nil
        coverageWaiting = false
    }

    private func endVisit() {
        visitTask?.cancel()
        visitTask = nil
        scene?.flock.clear()
        scene?.forget()
        surface?.refreshActivity()
    }

    private func configurationChanged() {
        guard let effect else { return }
        if effect.visitFrequency != lastFrequency {
            lastFrequency = effect.visitFrequency
            if isIdle { scheduleNextVisit() }
        }
        // Crossings last up to a minute, so new colors reach butterflies already here.
        let followsTheme = effect.colorMode == .garden || effect.colorMode == .themeAdaptive
        if effect.colorMode != lastColorMode || (followsTheme && effect.themeColors != lastPalette) {
            lastColorMode = effect.colorMode
            lastPalette = effect.themeColors
            if let flock = scene?.flock, !flock.visitors.isEmpty { flock.recast(effect.cast(flock.visitors.count)) }
        }
    }

    // MARK: Each frame

    /// Moves the visit on and reports whether anything is left to draw.
    func advance(_ dt: Double, now: Double) -> Bool {
        guard let scene, let effect else { return false }
        if effect.textAvoidanceEnabled { tracker?.tick(now: now) }
        let still = UIAccessibility.isReduceMotionEnabled
        fraction.retarget(EffectSceneFraction.visible(height: viewSize.height, bottomInset: bottomInset), at: now, animated: !still)
        let conditions = conditions(now: now)
        scene.light = effect.light
        scene.flock.restyle(calm: conditions.calm, still: still)
        scene.advance(dt, conditions)
        if scene.flock.isEmpty {
            scene.forget()
            if hasStarted { scheduleNextVisit() }
            return false
        }
        return true
    }

    private func conditions(now: Double) -> ButterflyFlock.Conditions {
        let still = UIAccessibility.isReduceMotionEnabled
        let field = effect?.textAvoidanceEnabled == true ? tracker?.field : nil
        return ButterflyFlock.Conditions(size: viewSize, floor: Double(viewSize.height) * fraction.value(at: now),
                                         field: field?.isActive == true ? field : nil,
                                         calm: still || effect?.flutterEnabled != true, still: still,
                                         economical: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    // MARK: Scheduling

    private func scheduleNextVisit(first: Bool = false) {
        guard let effect else { return }
        var interval: Double
        if previewMode {
            interval = first ? 0.3 : .random(in: 6...10)
        } else {
            interval = .random(in: first ? effect.visitFrequency.firstVisitRange : effect.visitFrequency.intervalRange)
            if ProcessInfo.processInfo.isLowPowerModeEnabled { interval *= 2 }
        }
        Self.logger.info("Next butterfly visit in \(interval, format: .fixed(precision: 1))s")
        scheduleVisit(in: interval)
    }

    private func scheduleVisit(in seconds: Double, asked: Bool = false) {
        visitTask?.cancel()
        visitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds), tolerance: .seconds(max(seconds * 0.1, 0.05)))
            guard !Task.isCancelled else { return }
            await self?.beginVisit(asked: asked)
        }
    }

    /// Settings' Visit Now. The user asked, so a full screen doesn't put it off.
    func requestVisit() { scheduleVisit(in: 0, asked: true) }

    private func beginVisit(asked: Bool) async {
        guard let effect, UIApplication.shared.applicationState != .background else { return }
        if scene == nil {
            do {
                scene = ButterflyScene(assets: try await ButterflyAssetStore.load(), flock: ButterflyFlock())
            } catch {
                Self.logger.error("Butterflies unavailable: \(String(describing: error), privacy: .public)")
                return
            }
            guard !Task.isCancelled else { return }
        }
        guard let scene, viewSize.width > 50, viewSize.height > 50 else { return scheduleVisit(in: 2, asked: asked) }

        let now = CACurrentMediaTime()
        if effect.textAvoidanceEnabled, let tracker {
            tracker.scanForSpawn(now: now)
            // Only wait on real data, and resume a little below where it paused.
            let field = tracker.field
            if !asked, field.isValid, field.coverage > (coverageWaiting ? CoverageGate.resume : CoverageGate.suppress) {
                coverageWaiting = true
                Self.logger.info("Butterfly visit put off: \(Int(field.coverage * 100))% text coverage")
                return scheduleVisit(in: .random(in: 20...40))
            }
        }
        coverageWaiting = false

        fraction.retarget(EffectSceneFraction.visible(height: viewSize.height, bottomInset: bottomInset), at: now, animated: false)
        let roll = Double.random(in: 0..<1)
        let count = (roll < 0.45 ? 1 : (roll < 0.80 ? 2 : 3)) + (effect.moreButterflies ? 1 : 0)
        let conditions = conditions(now: now)
        let guests = effect.cast(count)
        var invitation = ButterflyFlock.Invitation(guests: guests, speed: effect.speed, spread: previewMode ? 2 : 4)
        // Previews always show the flower; elsewhere it stays a small surprise.
        if effect.perchingEnabled, !conditions.still, previewMode || asked || Double.random(in: 0..<1) < 0.6, let lead = guests.first {
            invitation.flower = effect.flower(for: lead)
        }
        scene.flock.invite(invitation, conditions)
        Self.logger.info("Butterfly visit: \(count) arriving")
        surface?.refreshActivity()
    }
}
