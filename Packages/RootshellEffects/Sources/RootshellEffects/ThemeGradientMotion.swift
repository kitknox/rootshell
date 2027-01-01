//
//  ThemeGradientMotion.swift
//  rootshell
//
//  Where the Theme Gradient's glows are and which colors they have at a
//  moment. No view code, so tests and a harness can step it.
//

import Foundation

/// One frame's arrangement. The default is the still gradient.
struct ThemeGradientPose: Equatable {
    /// Uv distance of each glow from its home, in shader order.
    var offsets = [SIMD2<Double>](repeating: .zero, count: 4)
    var radii = SIMD4<Double>(repeating: 1)
    /// Angles of the two warp waves per axis.
    var warpPhases = SIMD4<Double>.zero
    /// 0 is undistorted.
    var warp = 0.0
}

struct ThemeGradientMotion {
    private struct Path {
        /// Uv from the glow's home to the middle of its path.
        let center: SIMD2<Double>
        let travel: SIMD2<Double>
        /// Seconds at speed 1.
        let period: SIMD2<Double>
        /// Size while drifting: a small glow on its own reads as a ball.
        let spread: Double
        let breath: Double
    }

    // Periods share no common multiple, so the motion never visibly loops.
    private static let paths = [
        Path(center: SIMD2(0.20, 0.20), travel: SIMD2(0.32, 0.34), period: SIMD2(37, 29), spread: 1, breath: 19),
        Path(center: SIMD2(-0.16, -0.10), travel: SIMD2(0.35, 0.24), period: SIMD2(31, 41), spread: 1, breath: 29),
        Path(center: SIMD2(-0.18, 0.05), travel: SIMD2(0.28, 0.34), period: SIMD2(43, 33), spread: 1.25, breath: 23),
        Path(center: SIMD2(0.15, 0.08), travel: SIMD2(0.30, 0.32), period: SIMD2(34, 39), spread: 1.9, breath: 17),
    ]
    private static let breathing = 0.15
    private static let warpPeriods = SIMD4<Double>(43, 31, 37, 47)
    private static let settleDuration = 2.5

    /// Seconds of drift, scaled by speed.
    private(set) var phase: Double
    /// 0 is the still gradient, 1 the full motion.
    private var amount: Double?
    private var lastTime: TimeInterval?

    init(phase: Double = 0) { self.phase = phase }

    /// Easing between the still gradient and the full motion.
    private(set) var isSettling = false

    /// Freezes the drift, so the next running frame resumes without a jump.
    mutating func hold() { lastTime = nil }

    /// `eases` lets a change of `drift` glide; otherwise it applies at once.
    mutating func advance(to time: TimeInterval, speed: Double, drift: Bool, running: Bool, eases: Bool) {
        let target = drift ? 1.0 : 0.0
        let step = running ? lastTime.map { min(max(time - $0, 0), 0.5) } ?? 0 : 0
        lastTime = running ? time : nil
        phase += step * speed
        if let amount, eases {
            let change = step / Self.settleDuration
            self.amount = amount + min(max(target - amount, -change), change)
        } else {
            amount = target
        }
        isSettling = amount != target
    }

    var pose: ThemeGradientPose {
        let linear = amount ?? 0
        guard linear > 0 else { return ThemeGradientPose() }
        let share = linear * linear * (3 - 2 * linear)
        var pose = ThemeGradientPose()
        for (index, path) in Self.paths.enumerated() {
            let start = Double(index) * 1.7
            // The slower second wave keeps a path from being a plain ellipse.
            let wander = SIMD2(
                0.75 * wave(path.period.x, start) + 0.25 * wave(path.period.x * 1.618, start * 3.1),
                0.75 * wave(path.period.y, start * 2.3) + 0.25 * wave(path.period.y * 1.618, start * 1.3))
            pose.offsets[index] = (path.center + path.travel * wander) * share
            pose.radii[index] = 1 + (path.spread * (1 + Self.breathing * wave(path.breath, start)) - 1) * share
        }
        for index in 0..<4 { pose.warpPhases[index] = angle(Self.warpPeriods[index], Double(index) * 1.3) }
        pose.warp = share
        return pose
    }

    /// Wrapped, since the shader takes it as a Float.
    private func angle(_ period: Double, _ start: Double) -> Double {
        2 * .pi * (phase / period).truncatingRemainder(dividingBy: 1) + start
    }

    private func wave(_ period: Double, _ start: Double) -> Double { sin(angle(period, start)) }
}

/// Crossfades palette changes.
struct ThemeGradientColorFade {
    private var target: ThemeGradientPalette?
    private var current: [SIMD3<Double>] = []
    private var from: [SIMD3<Double>]?
    private var start: TimeInterval = 0

    private static let duration: TimeInterval = 0.8

    var isRunning: Bool { from != nil }

    mutating func colors(for palette: ThemeGradientPalette, at time: TimeInterval, animated: Bool) -> [SIMD3<Double>] {
        if palette != target {
            from = animated && target != nil ? current : nil
            start = time
            target = palette
        }
        guard animated, let from else {
            self.from = nil
            current = palette.colors
            return current
        }
        let t = min(max((time - start) / Self.duration, 0), 1)
        if t >= 1 { self.from = nil }
        let eased = t * t * (3 - 2 * t)
        current = zip(from, palette.colors).map { $0 + ($1 - $0) * eased }
        return current
    }
}
