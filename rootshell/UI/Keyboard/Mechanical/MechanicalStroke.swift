import Foundation

/// How a mechanical switch moves: 0 is a key at rest, 1 one that has bottomed
/// out. Pure, so a stroke can be joined halfway from its clock alone.
nonisolated struct MechanicalStroke: Equatable, Sendable {
    let from: Double
    let to: Double
    let start: TimeInterval
    /// A tap lifted before the key bottomed out still finishes going down first.
    private let bottoms: Bool

    /// A finger drives the key down; the spring alone brings it back.
    static let pressTime = 0.045
    /// From letting go until the cap first meets the top of its housing.
    static let riseTime = 0.055
    private static let settle = 20.0

    private init(from: Double, to: Double, start: TimeInterval, bottoms: Bool = false) {
        self.from = from; self.to = to; self.start = start; self.bottoms = bottoms
    }

    static func resting(at depth: Double) -> Self { Self(from: depth, to: depth, start: -.infinity) }

    /// The stroke that takes over from this one at `time`.
    func moving(to depth: Double, at time: TimeInterval) -> Self {
        let now = self.depth(at: time)
        let falling = depth < 1 && now < 1 && (to == 1 || (bottoms && time - start < fall))
        return Self(from: now, to: depth, start: time, bottoms: falling)
    }

    private var fall: TimeInterval { bottoms ? Self.pressTime * (1 - from) : 0 }

    var duration: TimeInterval {
        if from == to, !bottoms { return 0 }
        return to > from && !bottoms ? Self.pressTime * (to - from) : fall + Self.riseTime * 3
    }

    func depth(at time: TimeInterval) -> Double {
        let t = time - start
        guard t > 0 else { return from }
        guard t < duration else { return to }
        if to > from, !bottoms { return from + (to - from) * Self.push(t / duration) }
        if t < fall { return from + (1 - from) * Self.push(t / fall) }
        // The cap springs up against its housing and rebounds off it, a little less each time.
        let risen = t - fall, peak = bottoms ? 1 : from
        return to + (peak - to) * exp(-Self.settle * risen) * abs(cos(.pi / 2 * risen / Self.riseTime))
    }

    /// Slow off the top, where the spring is stiffest against the finger.
    private static func push(_ t: Double) -> Double { t * t * (1.9 - 0.9 * t) }

    /// Depths evenly spaced over the whole stroke, for a keyframe animation.
    func samples(every step: TimeInterval = 1.0 / 120) -> [Double] {
        guard duration > 0 else { return [to] }
        let count = max(2, Int((duration / step).rounded(.up)) + 1)
        return (0..<count).map { depth(at: start + duration * Double($0) / Double(count - 1)) }
    }
}
