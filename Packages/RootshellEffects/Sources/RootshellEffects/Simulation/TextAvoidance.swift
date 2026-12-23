import Foundation

// MARK: - Field Snapshot

/// What the effects consume each frame. All geometry is in the effect
/// canvas's coordinate space (points, origin top-left).
public nonisolated struct TextAvoidanceField: Sendable {
    public init() {}

    /// Occupied-text band rects (≤ maxBands, already padded for readability)
    public var bands: [CGRect] = []
    /// Cursor-cell center and core bubble radius
    public var cursorCenter: CGPoint = .zero
    public var cursorRadius: CGFloat = 0
    /// Cursor bubble trustworthy (refreshed every tick)
    public var hasCursor = false
    /// Occupied cells ÷ viewport cells, from the last successful scan
    public var coverage: Double = 0
    /// Bands + coverage trustworthy (a scan succeeded for this terminal at
    /// the current grid). False ⇒ no band forces and the spawn gate stays
    /// OPEN — visits are never suppressed without data.
    public var isValid = false

    public var isActive: Bool { isValid || hasCursor }
}

nonisolated enum CoverageGate {
    /// Above this occupied-cell fraction, visits pause (nowhere text-free to fly)
    static let suppress = 0.85
    /// Once paused, resume only below this (hysteresis against flapping)
    static let resume = 0.80
}

// MARK: - Force Math

/// Pure, unit-strength avoidance forces; each effect multiplies by its own
/// tuned constants so butterflies can dart while jellyfish lean.
nonisolated enum TextAvoidanceForce {
    struct Sample {
        var bandFx = 0.0
        var bandFy = 0.0
        var cursorFx = 0.0
        var cursorFy = 0.0
        var agitation = 0.0
    }

    /// Evaluate the field at a creature position. Band forces need a valid
    /// scan; the cursor bubble only needs the live per-tick cursor.
    static func evaluate(
        at p: CGPoint,
        field: TextAvoidanceField,
        bandRadius: Double,
        cursorInfluenceScale: Double,
        seed: Int
    ) -> Sample {
        var s = Sample()
        if field.isValid {
            for rect in field.bands {
                accumulateBand(&s, p: p, rect: rect, radius: bandRadius)
            }
        }
        if field.hasCursor {
            accumulateCursor(
                &s, p: p, center: field.cursorCenter,
                core: Double(field.cursorRadius),
                influence: Double(field.cursorRadius) * cursorInfluenceScale,
                seed: seed)
        }
        return s
    }

    private static func accumulateBand(_ s: inout Sample, p: CGPoint, rect: CGRect, radius: Double) {
        let cx = min(max(p.x, rect.minX), rect.maxX)
        let cy = min(max(p.y, rect.minY), rect.maxY)
        let dx = Double(p.x - cx)
        let dy = Double(p.y - cy)
        let d2 = dx * dx + dy * dy
        if d2 > 0 {
            let d = d2.squareRoot()
            guard d < radius else { return }
            let w = 1 - d / radius
            let mag = w * w
            s.bandFx += mag * dx / d
            s.bandFy += mag * dy / d
            s.agitation = max(s.agitation, 0.25 * w)
        } else {
            // Inside a band: push along the edge normals blended by inverse
            // distance — matches the nearest edge when one clearly wins but
            // stays continuous across the rect's medial axes (a hard nearest-
            // edge pick flips sign there, which reads as jitter while a lane
            // drifts past the midline). Vertical escape still naturally wins
            // over a wide text band, and there's no distance blow-up.
            let dLeft = Double(p.x - rect.minX)
            let dRight = Double(rect.maxX - p.x)
            let dTop = Double(p.y - rect.minY)
            let dBottom = Double(rect.maxY - p.y)
            let eps = 6.0
            var nx = 1 / (dRight + eps) - 1 / (dLeft + eps)
            var ny = 1 / (dBottom + eps) - 1 / (dTop + eps)
            let norm = (nx * nx + ny * ny).squareRoot()
            if norm > 1e-6 {
                nx /= norm
                ny /= norm
            } else {
                nx = 0; ny = -1   // dead center: escape upward
            }
            // Ramp 1 → 1.5 over the first few points of depth so the
            // magnitude is also continuous across the band boundary
            // (the outside falloff reaches w = 1 there).
            let mag = 1.0 + 0.5 * min(1, min(dLeft, dRight, dTop, dBottom) / 12)
            s.bandFx += mag * nx
            s.bandFy += mag * ny
            s.agitation = max(s.agitation, 0.25)
        }
    }

    private static func accumulateCursor(
        _ s: inout Sample, p: CGPoint, center: CGPoint,
        core: Double, influence: Double, seed: Int
    ) {
        var dx = Double(p.x - center.x)
        var dy = Double(p.y - center.y)
        var d = (dx * dx + dy * dy).squareRoot()
        if d < 0.5 {
            // Degenerate overlap: deterministic tie-break direction
            let h = Double(seed & 0xffff) / 65535.0 * 2 * .pi
            dx = cos(h)
            dy = sin(h)
            d = 1
        }
        guard d < influence else { return }
        let w = d <= core ? 1.0 : 1 - (d - core) / max(influence - core, 1)
        let mag = w * w
        s.cursorFx += mag * dx / d
        s.cursorFy += mag * dy / d
        s.agitation = max(s.agitation, 0.8 * w)
    }

    // MARK: Lane scoring

    /// How badly a straight crossing lane collides with the field. Sampled
    /// along the on-screen span; a perch point (where the creature lingers)
    /// counts triple. `tMax` < 1 scores only the early part of the lane
    /// (jellyfish that sink out mid-crossing never reach the far side).
    static func lanePenalty(
        entryY: Double,
        exitYDrift: Double,
        entryFromLeft: Bool,
        perchProgress: Double? = nil,
        tMax: Double = 1.0,
        in size: CGSize,
        field: TextAvoidanceField
    ) -> Double {
        guard field.isActive, size.width > 1, size.height > 1 else { return 0 }
        let laneRadius = 40.0
        let cursorInfluence = Double(field.cursorRadius) * 2

        func penalty(at t: Double) -> Double {
            let xFrac = entryFromLeft ? t : 1 - t
            let p = CGPoint(x: size.width * xFrac,
                            y: size.height * (entryY + exitYDrift * t))
            var pen = 0.0
            if field.isValid {
                for rect in field.bands {
                    let cx = min(max(p.x, rect.minX), rect.maxX)
                    let cy = min(max(p.y, rect.minY), rect.maxY)
                    let dx = Double(p.x - cx)
                    let dy = Double(p.y - cy)
                    let d = (dx * dx + dy * dy).squareRoot()
                    if d < laneRadius {
                        let w = 1 - d / laneRadius
                        pen += w * w
                    }
                }
            }
            if field.hasCursor, cursorInfluence > 0 {
                let dx = Double(p.x - field.cursorCenter.x)
                let dy = Double(p.y - field.cursorCenter.y)
                let d = (dx * dx + dy * dy).squareRoot()
                if d < cursorInfluence {
                    let w = 1 - d / cursorInfluence
                    pen += 3 * w * w
                }
            }
            return pen
        }

        let samples = 12
        var total = 0.0
        for i in 0..<samples {
            total += penalty(at: (Double(i) + 0.5) / Double(samples) * tMax)
        }
        if let perchProgress, perchProgress <= tMax {
            total += penalty(at: perchProgress) * 3
        }
        return total
    }

    /// Spawn-time lane selection: draw a handful of candidate entry heights,
    /// score each lane against the field, and pick randomly among the
    /// near-best so lanes stay varied instead of converging on one corridor.
    static func pickEntryY(
        in range: ClosedRange<Double>,
        entryFromLeft: Bool,
        field: TextAvoidanceField?,
        viewSize: CGSize
    ) -> Double {
        let fallback = Double.random(in: range)
        guard let field, field.isActive, viewSize.width > 1 else { return fallback }
        var candidates = [fallback]
        for _ in 0..<5 {
            candidates.append(Double.random(in: range))
        }
        let scored = candidates.map { y in
            (y, lanePenalty(entryY: y, exitYDrift: 0, entryFromLeft: entryFromLeft,
                            in: viewSize, field: field))
        }
        guard let best = scored.min(by: { $0.1 < $1.1 })?.1 else { return fallback }
        return scored.filter { $0.1 <= best + 0.15 }.randomElement()?.0 ?? fallback
    }
}
