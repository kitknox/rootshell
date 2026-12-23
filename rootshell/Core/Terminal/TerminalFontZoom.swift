//
//  TerminalFontZoom.swift
//  rootshell
//

import Foundation

/// The arithmetic behind pinch and keyboard font sizing. Sizes are in points,
/// in tenths: finer than a device pixel of cell width.
nonisolated enum TerminalFontZoom {
    static let limits = 1.0...255.0
    /// Where a pinch stops. Key bindings can still go past it.
    static let pinchLimits = 4.0...72.0
    private static let stepRatio = 1.05

    static func rounded(_ size: Double) -> Double {
        let clamped = min(max(size, limits.lowerBound), limits.upperBound)
        return (clamped * 10).rounded() / 10
    }

    /// One step from `size`: 5%, or `points` when the binding names an amount.
    static func stepped(_ size: Double, larger: Bool, points: Double? = nil) -> Double {
        if let points { return rounded(larger ? size + points : size - points) }
        // At least a tenth, so tiny sizes still move.
        return rounded(larger
            ? max(size * stepRatio, size + 0.1)
            : min(size / stepRatio, size - 0.1))
    }
}

/// A font pinch in progress, or its last change still being applied.
struct TerminalFontPinch {
    var startSize: Double = 0
    /// Gesture scale at which the text is `startSize`.
    var anchorScale: CGFloat = 1
    /// The latest size the fingers asked for that has not been sent.
    var pendingSize: Double?
    var isApplying = false

    /// The size for a gesture scale. Past a limit the anchor follows the
    /// fingers, so reversing the pinch responds at once.
    mutating func size(atScale scale: CGFloat) -> Double {
        let limits = TerminalFontZoom.pinchLimits
        let lower = min(limits.lowerBound, startSize)
        let upper = max(limits.upperBound, startSize)
        let wanted = startSize * Double(scale / anchorScale)
        let size = min(max(wanted, lower), upper)
        if size != wanted { anchorScale = scale * CGFloat(startSize / size) }
        return TerminalFontZoom.rounded(size)
    }
}
