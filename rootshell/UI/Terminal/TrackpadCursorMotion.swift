import CoreGraphics
import Foundation

/// Where the terminal's trackpad cursor sits, moved by relative finger deltas.
///
/// Gain rises with finger speed so a slow stroke lands on a single cell while
/// a flick crosses the pane. The curve matches the Screen Sharing trackpad
/// pointer so both feel the same under the finger.
nonisolated struct TrackpadCursorMotion: Equatable, Sendable {
    static let minimumGain: CGFloat = 0.9
    static let maximumGain: CGFloat = 2.2
    static let gainVelocityFloor: CGFloat = 50
    static let gainVelocityCeiling: CGFloat = 600
    /// Weight of the newest speed sample; absorbs uneven touch delivery.
    static let smoothingFactor: CGFloat = 0.4
    static let minimumInterval: Double = 0.001

    private(set) var position: CGPoint = .zero
    private var velocity: CGFloat = 0
    private var lastTimestamp: Double?

    /// Starts a stroke: its first sample has no interval, so it moves unaccelerated.
    mutating func beginStroke() {
        velocity = 0
        lastTimestamp = nil
    }

    mutating func move(by delta: CGPoint, at timestamp: Double, within bounds: CGRect) {
        guard delta.x.isFinite, delta.y.isFinite, timestamp.isFinite else { return }
        if let lastTimestamp {
            let interval = max(timestamp - lastTimestamp, Self.minimumInterval)
            let sample = hypot(delta.x, delta.y) / CGFloat(interval)
            velocity += (sample - velocity) * Self.smoothingFactor
        }
        lastTimestamp = timestamp
        let gain = Self.gain(forVelocity: velocity)
        position = Self.clamped(
            CGPoint(x: position.x + delta.x * gain, y: position.y + delta.y * gain),
            to: bounds
        )
    }

    mutating func place(at point: CGPoint, within bounds: CGRect) {
        position = Self.clamped(point, to: bounds)
    }

    static func gain(forVelocity pointsPerSecond: CGFloat) -> CGFloat {
        guard pointsPerSecond.isFinite else { return minimumGain }
        let progress = (pointsPerSecond - gainVelocityFloor) / (gainVelocityCeiling - gainVelocityFloor)
        let clampedProgress = min(max(progress, 0), 1)
        return minimumGain + (maximumGain - minimumGain) * clampedProgress
    }

    /// Keeps the hot spot inside the pane; an empty pane pins it to the origin.
    static func clamped(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        guard bounds.width > 1, bounds.height > 1,
              point.x.isFinite, point.y.isFinite else { return bounds.origin }
        return CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX - 1),
            y: min(max(point.y, bounds.minY), bounds.maxY - 1)
        )
    }
}
