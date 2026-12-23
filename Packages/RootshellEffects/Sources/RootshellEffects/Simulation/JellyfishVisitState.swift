//
//  JellyfishVisitState.swift
//  rootshell
//
//  Visit lifecycle for the Jellyfish background effect. Jellyfish occasionally
//  drift across the lower part of the terminal, pulsing their bells in a
//  contract-and-coast swim rhythm with tentacles trailing behind. The Original
//  style is simulated here on the main thread; the Enhanced style is handed to
//  a renderer that runs on its own. Between visits the effect is fully idle.
//

import SwiftUI
import UIKit
import Combine
import os.log

// MARK: - Visit State

/// Visit lifecycle manager (modeled on `ButterflyVisitState`): schedules
/// occasional visits, spawns one to a few jellies, prunes those that have
/// exited, and exposes `isIdle` to pause the render timeline entirely
/// between visits. Each `JellyfishView` owns its own instance, so the
/// settings preview's frequent visits never affect the live overlay.
@MainActor
public final class JellyfishVisitState: ObservableObject {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "Jellyfish")

    // MARK: Published State

    /// The Original style's animals. Deliberately NOT `@Published`: the Canvas
    /// timeline already redraws every frame while a visit is in progress, so
    /// publishing every tentacle write would only add body invalidations.
    private var swarm = JellyfishSwarm()
    var jellies: [Jellyfish] { swarm.jellies }

    /// Animals in the water, whoever draws them.
    private var population = 0

    /// True when no jellies are on screen; drives the paused render timeline.
    @Published private(set) var isIdle = true

    // MARK: Visit Frequency

    public enum VisitFrequency: String, Codable, CaseIterable {
        case frequent
        case occasional
        case rare

        public var displayName: String {
            switch self {
            case .frequent: return String(localized: "Frequent", bundle: .module, comment: "Jellyfish visit frequency: every 1-2 minutes")
            case .occasional: return String(localized: "Occasional", bundle: .module, comment: "Jellyfish visit frequency: every 3-6 minutes")
            case .rare: return String(localized: "Rare", bundle: .module, comment: "Jellyfish visit frequency: every 10-20 minutes")
            }
        }

        public var intervalDescription: String {
            switch self {
            case .frequent: return String(localized: "About every 1–2 minutes", bundle: .module, comment: "Caption for frequent jellyfish visits")
            case .occasional: return String(localized: "About every 3–6 minutes", bundle: .module, comment: "Caption for occasional jellyfish visits")
            case .rare: return String(localized: "About every 10–20 minutes", bundle: .module, comment: "Caption for rare jellyfish visits")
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

    // MARK: Stage

    /// The Enhanced style's renderer. While there is one, it owns the animals
    /// and reports back when they have left.
    struct Stage {
        let owner: ObjectIdentifier
        let enter: ([Jellyfish]) -> Void
        let clear: (_ generation: Int) -> Void
        let avoid: (TextAvoidanceField?) -> Void
    }

    var stage: Stage? {
        didSet {
            guard stage?.owner != oldValue?.owner, population > 0 else { return }
            // Whoever was swimming went with the old renderer.
            emptyWater()
            if hasStarted { scheduleNextVisit(first: true) }
        }
    }
    private var generation = 0
    private var fieldTask: Task<Void, Never>?

    /// Called by the renderer as animals leave.
    func departed(_ count: Int, generation: Int) {
        guard generation == self.generation, population > 0 else { return }
        population = max(population - count, 0)
        if population == 0 { finishVisit() }
    }

    private func finishVisit() {
        isIdle = true
        fieldTask?.cancel()
        fieldTask = nil
        if hasStarted { scheduleNextVisit() }
    }

    private func emptyWater() {
        generation += 1
        population = 0
        swarm.jellies = []
        isIdle = true
        fieldTask?.cancel()
        fieldTask = nil
        stage?.clear(generation)
    }

    /// The renderer steers slowly, so it needs the text only a few times a second.
    private func shareField() {
        guard fieldTask == nil, let stage, let tracker else { return }
        fieldTask = Task { [weak self] in
            while !Task.isCancelled, let self, !self.isIdle {
                if self.lastTextAvoidanceEnabled { tracker.tick(now: self.frameTime(at: .now)) }
                stage.avoid(self.lastTextAvoidanceEnabled ? tracker.field : nil)
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    // MARK: Internal State

    /// Animation clock epoch; frame times are seconds since this date
    private let epoch = Date.now

    private weak var effect: JellyfishEffect?
    private var previewMode = false
    private var hasStarted = false
    private var visitTask: Task<Void, Never>?
    private var configCancellable: AnyCancellable?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var lastFrequency: VisitFrequency = .occasional
    private var lastVisitors = JellyfishEffect.Visitors.mixed
    private var lastTextAvoidanceEnabled = true

    /// Terminal-text tracker (nil in previews, which have no terminal behind
    /// them). Ticked from update(), so it costs nothing while idle.
    private var tracker: (any EffectTextTracking)?
    /// Latched true while visits are paused on a mostly-full screen; the
    /// spawn gate then requires coverage below the resume threshold
    private var coverageWaiting = false
    private var upcoming: [JellyfishSpecies] = []
    private var lastSpecies: JellyfishSpecies?

    /// Current view size, kept fresh by the view for spawn geometry
    var viewSize: CGSize = .zero
    /// Covered by the keyboard. The Enhanced style swims above it.
    var bottomInset: CGFloat = 0
    private var waterSize: CGSize {
        guard stage != nil else { return viewSize }
        return CGSize(width: viewSize.width, height: viewSize.height * EffectSceneFraction.visible(height: viewSize.height, bottomInset: bottomInset))
    }

    /// Effect canvas frame in global coordinates, kept fresh by the view so
    /// the tracker can convert terminal-space rects into canvas space
    var canvasFrameInGlobal: CGRect = .zero {
        didSet { tracker?.canvasFrameInGlobal = canvasFrameInGlobal }
    }

    // MARK: Clock

    nonisolated func frameTime(at date: Date) -> TimeInterval {
        date.timeIntervalSince(epoch)
    }

    // MARK: Lifecycle

    func start(effect: JellyfishEffect, previewMode: Bool) {
        guard !hasStarted else { return }
        hasStarted = true
        self.effect = effect
        self.previewMode = previewMode
        lastFrequency = effect.visitFrequency
        lastVisitors = effect.visitors
        lastTextAvoidanceEnabled = effect.textAvoidanceEnabled

        // Previews have no terminal behind them, so they never construct a
        // tracker — the toggle is a no-op there by design
        if !previewMode {
            let tracker = EffectEnvironment.makeTextTracker()
            tracker?.canvasFrameInGlobal = canvasFrameInGlobal
            self.tracker = tracker
        }

        // Re-arm the idle wait when the user changes visit frequency.
        // Shimmer and color changes need nothing here — both are read at
        // draw time, so they apply to jellies already in the water.
        configCancellable = effect.configurationDidChange.sink { [weak self] in
            guard let self, let effect = self.effect else { return }
            if effect.visitFrequency != self.lastFrequency {
                self.lastFrequency = effect.visitFrequency
                if self.isIdle { self.scheduleNextVisit() }
            }
            // A preview shows the new choice at once; a terminal keeps its guests.
            if effect.visitors != self.lastVisitors {
                self.lastVisitors = effect.visitors
                if self.previewMode { self.replaceVisitor() }
            }
            // Text Avoidance applies to jellies already in the water:
            // forces stop next frame and the home spring eases them back
            self.lastTextAvoidanceEnabled = effect.textAvoidanceEnabled
        }

        // The app keeps running in the background during long-lived SSH
        // sessions, so the visit timer would keep spawning and un-pause the
        // render timeline with no screen to draw to. Go fully idle instead.
        lifecycleObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.hasStarted else { return }
                self.visitTask?.cancel()
                self.visitTask = nil
                self.emptyWater()
            }
        })
        lifecycleObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.hasStarted, self.isIdle else { return }
                self.scheduleNextVisit()
            }
        })

        if population == 0 { scheduleNextVisit(first: true) } else { shareField() }
    }

    func stop(preservingVisit: Bool = false) {
        visitTask?.cancel()
        visitTask = nil
        configCancellable = nil
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        lifecycleObservers = []
        fieldTask?.cancel()
        fieldTask = nil
        if !preservingVisit { emptyWater() }
        hasStarted = false
        tracker = nil
        coverageWaiting = false
    }

    /// Called once per rendered frame; integrates the tentacle chains,
    /// prunes exited jellies, and goes idle (pausing the timeline) when the
    /// visit is over. Runs only while jellies are present, so it adds zero
    /// cost between visits.
    func update(frameTime: TimeInterval) {
        guard !swarm.jellies.isEmpty else { return }
        if lastTextAvoidanceEnabled {
            tracker?.tick(now: frameTime)
        }
        stepTentacles(frameTime: frameTime)
        let size = viewSize
        swarm.jellies.removeAll { $0.isComplete(at: frameTime, in: size) }
        population = swarm.jellies.count
        if population == 0 { finishVisit() }
    }

    /// Spawn a visit immediately (settings "Visit Now" and previews). The
    /// user asked, so the coverage gate is bypassed — lanes are still chosen
    /// around the text.
    func forceSpawn() {
        if previewMode, population > 0 { return replaceVisitor() }
        spawnVisit(ignoringCoverage: true)
    }

    private func replaceVisitor() {
        emptyWater()
        spawnVisit(ignoringCoverage: true)
    }

    func setReduceMotion(_ enabled: Bool) {
        for index in swarm.jellies.indices { swarm.jellies[index].calmDrift = enabled }
    }

    // MARK: - Tentacle Physics

    /// Tunable constants for the tentacle-chain simulation. Kept together
    /// for easy on-device tuning.
    private enum ChainConstants {
        static let segLenFactor: Double = 0.50
        static let armSegLenFactor: Double = 0.68
        static let stiffness: Double = 12           // exponential follow rate (1/s)
        static let calmStiffness: Double = 30       // Reduce Motion: near-rigid trailing
        static let swayAmp: Double = 5              // pt/s lateral water-current sway
        static let swayFreq: Double = 0.22          // Hz
        static let sinkBias: Double = 6             // pt/s downward settle, growing toward the tip
        static let dtClamp: Double = 0.10           // max integration step (s)
    }

    /// Per-frame chain integration: distance-constrained follow-the-leader
    /// with frame-rate-independent lag, plus a gentle water-current sway.
    /// Tentacle splay on each pulse is emergent — the rim anchors ride the
    /// squashing bell transform and the lagging chain flares as they snap
    /// back. O(jellies × chains × nodes) over tiny counts, no allocations.
    private func stepTentacles(frameTime: TimeInterval) {
        typealias K = ChainConstants
        let size = viewSize
        guard size.width > 1, size.height > 1 else { return }
        let field = lastTextAvoidanceEnabled ? tracker?.field : nil
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

        for i in swarm.jellies.indices {
            guard frameTime >= swarm.jellies[i].spawnFrameTime else { continue }

            // Read scalars into locals; never copy the whole struct out —
            // that would retain the node arrays and force a COW copy of
            // them on every write below
            let bellRadius = Double(swarm.jellies[i].bellRadius)
            let calm = swarm.jellies[i].calmDrift
            let phase0 = swarm.jellies[i].pulsePhase0
            let seeding = swarm.jellies[i].lastSimTime == nil
            let dt = swarm.jellies[i].lastSimTime.map { max(0, min(frameTime - $0, K.dtClamp)) } ?? 0

            // Integrate the text-avoidance spring before reading the bell
            // transform so the chains anchor to the displaced bell this frame
            swarm.steer(index: i, frameTime: frameTime, size: size, dt: dt, field: field, lowPower: lowPower)

            let transform = swarm.jellies[i].bellTransform(at: frameTime, in: size)
            let stiffness = calm ? K.calmStiffness : K.stiffness
            let swayScale = calm ? 0.25 : 1.0

            func stepChains(_ kp: WritableKeyPath<Jellyfish, [CGPoint]>,
                            count: Int, oral: Bool,
                            nodesPer: Int, segLen: Double) {
                for chain in 0..<count {
                    let anchor = oral ? CGPoint(x: swarm.jellies[i].oralArmAnchorX[chain], y: 0.08)
                        : swarm.jellies[i].tentacleAnchor(chain)
                    var parent = anchor.applying(transform)
                    let chainPhase = phase0 + Double(chain) * 1.7
                    for k in 0..<nodesPer {
                        let idx = chain * nodesPer + k
                        if seeding {
                            // Born hanging straight below the anchor
                            let seeded = CGPoint(x: parent.x, y: parent.y + segLen)
                            swarm.jellies[i][keyPath: kp][idx] = seeded
                            parent = seeded
                            continue
                        }
                        var p = swarm.jellies[i][keyPath: kp][idx]
                        var dx = p.x - parent.x
                        var dy = p.y - parent.y
                        let len = (dx * dx + dy * dy).squareRoot()
                        if len < 0.001 {
                            dx = 0; dy = segLen
                        } else {
                            dx *= segLen / len; dy *= segLen / len
                        }
                        // Distance-constrained target, direction preserved
                        let follow = 1 - exp(-dt * stiffness)
                        p.x += (parent.x + dx - p.x) * follow
                        p.y += (parent.y + dy - p.y) * follow
                        // Water current + settle, phase-offset down the chain
                        p.x += K.swayAmp * sin(2 * .pi * K.swayFreq * frameTime + chainPhase + Double(k) * 0.8) * dt * swayScale
                        p.y += K.sinkBias * dt * Double(k) / Double(nodesPer)
                        swarm.jellies[i][keyPath: kp][idx] = p
                        parent = p
                    }
                }
            }

            stepChains(\.tentacleNodes,
                       count: swarm.jellies[i].tentacleCount, oral: false,
                       nodesPer: swarm.jellies[i].tentacleNodesPer,
                       segLen: bellRadius * K.segLenFactor)
            stepChains(\.oralArmNodes,
                       count: swarm.jellies[i].oralArmCount, oral: true,
                       nodesPer: swarm.jellies[i].oralArmNodesPer,
                       segLen: bellRadius * K.armSegLenFactor)

            swarm.jellies[i].lastSimTime = frameTime
        }
    }

    // MARK: Scheduling

    private func scheduleNextVisit(first: Bool = false) {
        visitTask?.cancel()
        guard let effect else { return }

        var interval: Double
        if previewMode {
            interval = first ? 0.3 : Double.random(in: 3...6)
        } else {
            let frequency = effect.visitFrequency
            interval = first
                ? Double.random(in: frequency.firstVisitRange)
                : Double.random(in: frequency.intervalRange)
            if ProcessInfo.processInfo.isLowPowerModeEnabled {
                interval *= 2
            }
        }

        let waitSeconds = interval
        Self.logger.info("Next jellyfish visit in \(waitSeconds, format: .fixed(precision: 1))s")

        visitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(waitSeconds), tolerance: .seconds(max(waitSeconds * 0.1, 0.05)))
            guard !Task.isCancelled else { return }
            self?.spawnVisit()
        }
    }

    // MARK: Spawning

    private func spawnVisit(ignoringCoverage: Bool = false) {
        guard let effect else { return }
        // A sleeping visit task can fire mid-transition before the
        // didEnterBackground observer runs; the foreground observer re-arms
        guard UIApplication.shared.applicationState != .background else { return }
        guard viewSize.width > 50, viewSize.height > 50 else {
            // Layout not ready yet; try again shortly
            visitTask?.cancel()
            visitTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.spawnVisit()
            }
            return
        }

        // Preview shows one jelly at a time: crossings are long, so stacking
        // scheduled spawns would crowd the little preview box
        if previewMode, population > 0 {
            scheduleNextVisit()
            return
        }

        let now = frameTime(at: Date.now)

        // Text avoidance: refresh the field for lane selection, and defer the
        // visit while the screen is mostly full of text — a jelly would have
        // nowhere text-free to drift.
        var avoidField: TextAvoidanceField?
        if !previewMode, effect.textAvoidanceEnabled, let tracker {
            tracker.scanForSpawn(now: now)
            let field = tracker.field
            if field.isActive { avoidField = field }

            // Only ever gate WITH data (isValid); hysteresis so coverage
            // hovering near the threshold can't flap the gate.
            if !ignoringCoverage, field.isValid {
                let gate = coverageWaiting
                    ? CoverageGate.resume
                    : CoverageGate.suppress
                if field.coverage > gate {
                    coverageWaiting = true
                    let retry = Double.random(in: 20...40)
                    let coveragePct = Int(field.coverage * 100)
                    Self.logger.info("Jellyfish visit deferred: \(coveragePct)% text coverage, retry in \(retry, format: .fixed(precision: 0))s")
                    visitTask?.cancel()
                    visitTask = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(retry))
                        guard !Task.isCancelled else { return }
                        self?.spawnVisit()
                    }
                    return
                }
            }
        }
        coverageWaiting = false

        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

        // Usually one or two, occasionally a small bloom
        let roll = Double.random(in: 0..<1)
        var count = roll < 0.55 ? 1 : (roll < 0.90 ? 2 : 3)
        if effect.moreJellyfish { count += 1 }
        if lowPower || previewMode { count = 1 }
        count = min(count, JellyfishSwarm.maximumPopulation - population)
        guard count > 0 else { return }

        let visitors = JellyfishSpawn(
            viewSize: waterSize, speed: min(max(effect.speed, 0.25), 2.0), original: stage == nil, preview: previewMode,
            reduceMotion: reduceMotion, lowPower: lowPower, field: avoidField, species: nextSpecies(effect)
        ).visit(count: count, at: stage == nil ? now : 0)

        population += visitors.count
        isIdle = false
        if let stage {
            stage.enter(visitors)
            shareField()
        } else {
            swarm.jellies.append(contentsOf: visitors)
        }
        Self.logger.info("Jellyfish visit: \(visitors.count) drifting in")
    }

    /// Everyone gets a turn before anyone comes back.
    private func nextSpecies(_ effect: JellyfishEffect) -> JellyfishSpecies {
        if let chosen = effect.visitors.species { return chosen }
        if upcoming.isEmpty {
            upcoming = JellyfishSpecies.allCases.shuffled()
            if upcoming.last == lastSpecies { upcoming.reverse() }
        }
        lastSpecies = upcoming.popLast()
        return lastSpecies ?? .seaNettle
    }
}
