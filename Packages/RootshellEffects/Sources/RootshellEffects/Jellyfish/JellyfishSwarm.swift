// JellyfishSwarm.swift
// rootshell

import CoreGraphics
import Foundation

/// Everyone in the water, and the slow steering that keeps bells off the
/// terminal's text and off each other. Used on whichever thread draws them.
nonisolated struct JellyfishSwarm: Sendable {
    /// Bounds the work even with repeated Visit Now taps.
    static let maximumPopulation = 8

    var jellies: [Jellyfish] = []

    /// Tunable constants for the avoidance spring (text + mutual separation)
    /// — deliberately languid next to the butterflies' steering: a jelly
    /// leans clear over seconds, it never darts. Critically damped (ζ≈1) so
    /// there is no overshoot.
    private enum AvoidConstants {
        // The text field is sampled open-loop at the lane position, so a
        // sustained push settles at strength × weight / kSpring exactly.
        static let kSpring: Double = 2.5          // lazy return to the scripted lane
        static let damping: Double = 3.2          // ζ = 3.2/(2·√2.5) ≈ 1.0
        static let bandRadius: Double = 90        // wide standoff onset — react early
        static let bandStrength: Double = 150     // ≈90pt settled deep inside a band (1.5×150/2.5)
        static let cursorStrength: Double = 275   // ≈110pt settled inside the core bubble, no dart
        static let cursorInfluence: Double = 2.5  // wider shell than butterflies for earlier onset
        // Mutual separation is closed-loop by nature (it reacts to actual
        // rendered proximity), so keep its gradient (2·strength·w/radius)
        // near kSpring — repulsion this gentle can't ring, only relax.
        static let sepFactor: Double = 2.0        // standoff onset ÷ summed bell radii
        static let sepStrength: Double = 450      // stacked bells settle ~70–100pt apart
        static let maxVel: Double = 70            // ~5× cruise speed cap on any transient
        static let maxOffset: Double = 120        // bells + tentacle mass need more clearance
    }

    /// Spring-damped drift off the scripted lane: soft push off text bands,
    /// firmer push out of the cursor bubble, mutual separation so slow bells
    /// never stack, home spring back to the lane. Same integrator shape as
    /// the butterflies' social layer, tuned languid. A nil `field` leaves the
    /// text out of it. Writes only the CGVector scalars in place (COW-safe).
    mutating func steer(index i: Int, frameTime: TimeInterval, size: CGSize, dt: Double,
                        field: TextAvoidanceField?, lowPower: Bool) {
        typealias A = AvoidConstants
        guard dt > 0 else { return }

        // Reduce Motion (calmDrift) keeps the whole layer inert — lane
        // selection already happened at spawn; bleed any residual offset
        // home instead of freezing the bell displaced.
        guard !jellies[i].calmDrift else {
            let decay = exp(-dt / 0.4)
            jellies[i].avoidOffset.dx *= decay
            jellies[i].avoidOffset.dy *= decay
            jellies[i].avoidVel.dx *= decay
            jellies[i].avoidVel.dy *= decay
            return
        }
        let motionScale: Double = lowPower ? 0.6 : 1.0

        // Fade all forces out near the end of the crossing so avoidance can
        // never hold a jelly back from exiting. When the text toggle flips
        // off or the field drops out mid-visit, the home spring below bleeds
        // any residual displacement back to the lane on its own.
        let exitTaper = 1 - Jellyfish.smootherstep(0.9, 1.05, jellies[i].progress(at: frameTime))

        var fx = -A.kSpring * jellies[i].avoidOffset.dx - A.damping * jellies[i].avoidVel.dx
        var fy = -A.kSpring * jellies[i].avoidOffset.dy - A.damping * jellies[i].avoidVel.dy

        // Mutual separation: independent of the text-avoidance toggle, and
        // measured between the displaced render positions — actual on-screen
        // proximity is what must never happen. Bells push apart along the
        // center line; the differing lane speeds that cause an overtake also
        // guarantee the pair drifts back out of range afterwards.
        if exitTaper > 0 {
            let pi = jellies[i].renderPosition(at: frameTime, in: size)
            for j in jellies.indices where j != i {
                guard frameTime >= jellies[j].spawnFrameTime else { continue }
                let pj = jellies[j].renderPosition(at: frameTime, in: size)
                var dx = pi.x - pj.x
                var dy = pi.y - pj.y
                var d = (dx * dx + dy * dy).squareRoot()
                if d < 0.5 {
                    // Degenerate overlap: deterministic tie-break direction
                    let h = Double(jellies[i].id.hashValue & 0xffff) / 65535.0 * 2 * .pi
                    dx = cos(h); dy = sin(h); d = 1
                }
                let sepRadius = A.sepFactor * Double(jellies[i].bellRadius + jellies[j].bellRadius)
                guard d < sepRadius else { continue }
                let w = 1 - d / sepRadius
                let push = A.sepStrength * w * w * motionScale * exitTaper
                fx += push * dx / d
                fy += push * dy / d
            }
        }

        if let field, field.isActive, exitTaper > 0 {
            // Sampled at the LANE position: open-loop (never the displaced
            // renderPosition — the field's gradients would act as extra
            // stiffness the damping wasn't tuned for and the bell bounces),
            // and de-noised (the full scripted position carries wander +
            // pulse surge, which modulate a narrow corridor's opposing
            // gradients at pulse frequency into a visible wiggle).
            // Steady-state displacement is strength × weight / kSpring.
            let p = jellies[i].lanePosition(at: frameTime, in: size)
            let sample = TextAvoidanceForce.evaluate(
                at: p, field: field,
                bandRadius: A.bandRadius,
                cursorInfluenceScale: A.cursorInfluence,
                seed: jellies[i].id.hashValue)
            let fscale = motionScale * exitTaper
            // On a mostly-full screen the bands would shove from every side
            // at once; fall back to cursor-bubble-only
            if field.coverage <= CoverageGate.suppress {
                fx += A.bandStrength * sample.bandFx * fscale
                fy += A.bandStrength * sample.bandFy * fscale
            }
            fx += A.cursorStrength * sample.cursorFx * fscale
            fy += A.cursorStrength * sample.cursorFy * fscale
        }

        // Semi-implicit Euler with velocity/offset caps
        var vx = jellies[i].avoidVel.dx + fx * dt
        var vy = jellies[i].avoidVel.dy + fy * dt
        let speed = (vx * vx + vy * vy).squareRoot()
        if speed > A.maxVel, speed > 0 {
            let k = A.maxVel / speed
            vx *= k
            vy *= k
        }
        var ox = jellies[i].avoidOffset.dx + vx * dt
        var oy = jellies[i].avoidOffset.dy + vy * dt
        let off = (ox * ox + oy * oy).squareRoot()
        if off > A.maxOffset, off > 0 {
            let k = A.maxOffset / off
            ox *= k
            oy *= k
            // Press against the cap instead of buzzing: drop outward velocity
            let nx = ox / A.maxOffset, ny = oy / A.maxOffset
            let vn = vx * nx + vy * ny
            if vn > 0 {
                vx -= nx * vn
                vy -= ny * vn
            }
        }
        jellies[i].avoidVel.dx = vx
        jellies[i].avoidVel.dy = vy
        jellies[i].avoidOffset.dx = ox
        jellies[i].avoidOffset.dy = oy
    }
}
