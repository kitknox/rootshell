//
//  NeonGridMotion.swift
//  rootshell
//
//  What typing does to the Neon Grid's world. Pure and bounded: it knows where
//  a key sits and how it glows, never what it types.
//

#if !os(visionOS) && !targetEnvironment(macCatalyst)
import CoreGraphics
import Foundation

nonisolated struct NeonGridMotion: Sendable {
    enum Kind: Sendable { case letter, erase, enter }

    struct Press: Sendable {
        let id: Int
        let rect: CGRect
        let kind: Kind
        /// The floor line the key stands on, in cells from the middle, and how far either side its light spreads.
        let column: Double
        let halfWidth: Double
        /// Screen depth of the key, 0 at the horizon and 1 at the near edge.
        let start: Double
        /// The key's tube as linear light.
        let color: SIMD3<Float>
        var age = 0.0
        /// Seconds since the finger lifted; nil while it is down.
        var released: Double?
        fileprivate(set) var arrived = false

        fileprivate var isSpent: Bool { age > NeonGridMotion.lifetime && (released.map { $0 > NeonGridMotion.afterglow } ?? false) }
        fileprivate var isSettled: Bool { age > NeonGridMotion.lifetime && released == nil }

        var level: Double {
            let strike = 1 + 0.5 * exp(-age * 13)
            return released.map { strike * exp(-$0 * 6.5) } ?? strike
        }
        var ripple: Double { 16 + 300 * age / (1 + 0.45 * age) }
        var rippleGain: Double {
            let gain = kind == .enter ? 1.5 : (halfWidth > 1 ? 1.25 : 0.95)
            return gain * min(1, age * 16) * exp(-age * 3.0) * fade
        }
        /// Where the light has got to: away from the viewer, then toward.
        var heads: SIMD2<Double> {
            // Erasing calls it back from the sun instead.
            let away = kind == .erase ? start * (1 - exp(-age * 7)) : start * exp(-age * (kind == .enter ? 3.6 : 4.6))
            return SIMD2(away, max(start, 0.05) * exp(age * (start < 0.1 ? 4.6 : 3.0)))
        }
        var gains: SIMD2<Double> {
            let heads = heads
            let away = kind == .erase ? exp(-max(0, age - 0.30) * 9) : min(1, max(0, (heads.x - 0.02) / 0.06))
            let toward = kind == .erase ? 0 : max(0, 1 - pow(heads.y / 1.7, 3))
            return SIMD2(away, toward * 0.85) * fade * (kind == .enter ? 0.7 : 1)
        }
        var sweep: Double { kind == .enter ? 0.55 : 0 }
        private var fade: Double { min(1, max(0, (NeonGridMotion.lifetime - age) / 0.3)) }
    }

    static let lifetime = 1.25
    static let afterglow = 0.85
    static let capacity = 10
    /// Cells the floor scrolls before starting over. The shader's floor repeats over the same distance.
    static let lap = 10.0

    private(set) var presses: [Press] = []
    private(set) var travel = 0.0
    private(set) var speed = 0.0
    private(set) var slits = 0.0
    private(set) var energy = 0.0
    private(set) var flare = 0.0
    /// Light that has reached the sun but hasn't shown yet, so a flare swells instead of popping.
    private var arriving = 0.0

    var isMoving: Bool {
        abs(speed) > 0 || energy > 0 || flare > 0 || arriving > 0 || presses.contains { !$0.isSettled }
    }

    mutating func press(_ press: Press) {
        presses.removeAll { $0.id == press.id && $0.released != nil && $0.age > 0.5 }
        if let twin = presses.firstIndex(where: { $0.id == press.id && $0.released == nil }) { presses[twin].released = 0 }
        if presses.count >= Self.capacity {
            presses.remove(at: presses.firstIndex { $0.released != nil } ?? 0)
        }
        presses.append(press)
        // Erasing backs the floor up.
        let push = press.kind == .erase ? -1.5 : (press.kind == .enter ? 2.6 : 1.15)
        speed = max(-3.6, min(4.6, speed + push))
        energy = min(1, energy + 0.17)
    }

    mutating func release(_ id: Int) {
        for index in presses.indices where presses[index].id == id && presses[index].released == nil { presses[index].released = 0 }
    }

    mutating func releaseAll() {
        for index in presses.indices where presses[index].released == nil { presses[index].released = 0 }
    }

    mutating func advance(_ seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        // A stalled frame must not fling the floor forward when it resumes.
        let dt = min(seconds, 1.0 / 15.0)
        for index in presses.indices {
            presses[index].age += dt
            if let released = presses[index].released { presses[index].released = released + dt }
            if presses[index].kind != .erase, !presses[index].arrived, presses[index].heads.x < 0.05, presses[index].age > 0.12 {
                presses[index].arrived = true
                arriving = min(1, arriving + (presses[index].kind == .enter ? 1.1 : 0.40))
            }
        }
        presses.removeAll(where: \.isSpent)
        // Exact over the step, so 30 and 60 frames a second cover the same ground.
        let distance = speed * (1 - exp(-2.1 * dt)) / 2.1
        travel = Self.wrap(travel + distance, at: Self.lap)
        slits = Self.wrap(slits + distance * 0.16, at: 1)
        speed = Self.settle(speed, rate: 2.1, dt: dt, floor: 0.03)
        energy = Self.settle(energy, rate: 0.95, dt: dt, floor: 0.02)
        let shown = arriving < 0.01 ? arriving : arriving * (1 - exp(-8 * dt))
        arriving -= shown
        flare = Self.settle(min(1, flare + shown), rate: 3.4, dt: dt, floor: 0.01)
    }

    mutating func stop() {
        presses.removeAll()
        speed = 0; energy = 0; flare = 0; arriving = 0
    }

    private static func wrap(_ value: Double, at lap: Double) -> Double { value - lap * (value / lap).rounded(.down) }

    /// Exponential, with a little constant drag so the tail ends instead of creeping.
    private static func settle(_ value: Double, rate: Double, dt: Double, floor: Double) -> Double {
        let next = abs(value) * exp(-rate * dt) - floor * rate * dt
        return next <= floor * 0.5 ? 0 : (value < 0 ? -next : next)
    }
}
#endif
