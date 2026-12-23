// JellyfishSpawn.swift
// rootshell

import CoreGraphics
import Foundation

/// The dice behind one visit: who comes, how big, and along which lane.
nonisolated struct JellyfishSpawn {
    var viewSize: CGSize
    var speed: Double
    var original = false
    var preview = false
    var reduceMotion = false
    var lowPower = false
    var field: TextAvoidanceField?
    /// Who comes. A visit is a single species, as blooms are.
    var species: JellyfishSpecies = .seaNettle

    /// The group shares an entry edge; separated lanes plus long staggers
    /// keep the slow drifters from overlapping for a whole crossing. The
    /// shared height is drawn from the candidates that best clear the text.
    func visit(count: Int, at now: TimeInterval) -> [Jellyfish] {
        let entryEdge: JellyfishEntryEdge = Bool.random() ? .left : .right
        let baseEntryY = TextAvoidanceForce.pickEntryY(in: 0.40...0.70, entryFromLeft: entryEdge == .left, field: field, viewSize: viewSize)
        let laneOffsets: [Double] = [0, -0.10, 0.12, -0.20]
        var group: [Jellyfish] = []
        for index in 0..<count {
            let stagger = index == 0 ? 0 : Double.random(in: 3.0...10.0)
            group.append(jellyfish(at: now + stagger, entryEdge: entryEdge, baseEntryY: baseEntryY + laneOffsets[index % laneOffsets.count],
                                   takenLanes: group.map(\.entryY)))
        }
        return group
    }

    private func jellyfish(at spawnFrameTime: TimeInterval, entryEdge: JellyfishEntryEdge, baseEntryY: Double, takenLanes: [Double]) -> Jellyfish {
        let goldenRatio = 1.618033988749895
        let wanderFreq = Double.random(in: 0.015...0.035) * speed

        // Bias lanes to the lower band — a jelly crossing near the top reads
        // as a balloon, not something underwater
        var entryY = min(max(baseEntryY + Double.random(in: -0.06...0.06), 0.30), 0.78)

        // Most jellies drift across; some sink out the bottom mid-crossing
        let sinksOut = !preview && Double.random(in: 0..<1) < 0.25
        var exitYDrift: Double
        if sinksOut {
            exitYDrift = Double.random(in: 0.5...0.8)
        } else {
            exitYDrift = min(max(Double.random(in: -0.15...0.15), 0.30 - entryY), 0.80 - entryY)
        }

        // Refine this member's own jitter draw against the text field and
        // against the lanes earlier members of this visit already claimed —
        // the fixed lane offsets can collide after the 0.30–0.78 clamp, and
        // text scoring alone would happily converge every member on the same
        // clear corridor. A sinker leaves the lane early, so only its first
        // 60% is text-scored.
        if field != nil || !takenLanes.isEmpty {
            let tMax = sinksOut ? 0.6 : 1.0
            func penalty(entryY y: Double, exitYDrift drift: Double) -> Double {
                var p = 0.0
                if let field {
                    p += TextAvoidanceForce.lanePenalty(
                        entryY: y, exitYDrift: drift,
                        entryFromLeft: entryEdge == .left,
                        tMax: tMax, in: viewSize, field: field)
                }
                // Comparable weight to a lane brushing text, zero beyond a
                // bell-diameter-ish gap (0.12 of height)
                for taken in takenLanes {
                    let w = max(0, 1 - abs(y - taken) / 0.12)
                    p += 2.5 * w * w
                }
                return p
            }
            var bestPenalty = penalty(entryY: entryY, exitYDrift: exitYDrift)
            for _ in 0..<3 where bestPenalty > 0 {
                let candY = min(max(baseEntryY + Double.random(in: -0.10...0.10), 0.30), 0.78)
                let candDrift = sinksOut
                    ? Double.random(in: 0.5...0.8)
                    : min(max(Double.random(in: -0.15...0.15), 0.30 - candY), 0.80 - candY)
                let candPenalty = penalty(entryY: candY, exitYDrift: candDrift)
                if candPenalty < bestPenalty {
                    bestPenalty = candPenalty
                    entryY = candY
                    exitYDrift = candDrift
                }
            }
        }

        let crossingDuration = (preview
            ? original ? Double.random(in: 18...30) : Double.random(in: 28...40)
            : original ? Double.random(in: 45...120) : Double.random(in: 42...90)) / speed
        let visualDepth = Double.random(in: 0...1)
        let anatomy = species.anatomy
        let bellRadius: CGFloat
        if original {
            bellRadius = (preview ? CGFloat.random(in: 14...20) : CGFloat.random(in: 26...44)) * (0.78 + visualDepth * 0.22)
        } else {
            // Bigger windows get bigger animals, so one never looks like a speck.
            let room = min(viewSize.width, viewSize.height * 0.8)
            let base = preview ? min(max(min(viewSize.height * 0.15, viewSize.width * 0.19), 18), 110)
                : min(max(room * 0.115, 40), 84) * CGFloat.random(in: 0.88...1.14)
            bellRadius = base * (0.74 + visualDepth * 0.26) * CGFloat(anatomy.size)
        }
        let leadIn = original ? 8 : 1.6
        let wanderAmpX = Double.random(in: 0.02...0.04) * (reduceMotion ? 0.3 : 1.0)
        // Show the creature immediately in settings, including the full-size
        // showcase, instead of spending its first ten seconds offscreen.
        let arrival = spawnFrameTime
        let headStart = original ? 0.42 : Jellyfish.progress(across: 0.34, width: viewSize.width, radius: bellRadius, wander: wanderAmpX, leadIn: leadIn)
        let spawnFrameTime = preview ? spawnFrameTime - crossingDuration * headStart : spawnFrameTime

        // The Original style's strands; the Enhanced body grows its own.
        let tentacleCount = original ? Int.random(in: 6...10) : 0
        let oralArmCount = original ? Int.random(in: 2...4) : 0
        let tentacleNodesPer = 7, oralArmNodesPer = 9
        let tentacleAnchors = (0..<tentacleCount).map { i in
            -0.85 + 1.70 * Double(i) / Double(tentacleCount - 1) + Double.random(in: -0.04...0.04)
        }
        let armAnchors = (0..<oralArmCount).map { i in
            (Double(i) / Double(oralArmCount - 1) - 0.5) * 0.35 + Double.random(in: -0.03...0.03)
        }

        // Pre-scheduled shimmer ripples (dark themes render them)
        var shimmerTimes: [TimeInterval] = []
        if !reduceMotion, !lowPower {
            for _ in 0..<Int.random(in: original ? 0...2 : anatomy.flashes) {
                shimmerTimes.append(spawnFrameTime + crossingDuration * Double.random(in: 0.25...0.75))
            }
            if preview, !original {
                shimmerTimes.removeAll { $0 < arrival + 4 }
                shimmerTimes.append(arrival + 4)
            }
            // One light show ends before the next begins.
            shimmerTimes = shimmerTimes.sorted().reduce(into: []) { kept, time in
                if time - (kept.last ?? -.infinity) > Jellyfish.flashDuration { kept.append(time) }
            }
        }

        return Jellyfish(
            id: UUID(),
            species: species,
            spawnFrameTime: spawnFrameTime,
            entryEdge: entryEdge,
            entryY: entryY,
            exitYDrift: exitYDrift,
            sinksOut: sinksOut,
            crossingDuration: crossingDuration,
            leadIn: leadIn,
            wanderFreqX: wanderFreq,
            wanderFreqY: wanderFreq * goldenRatio * Double.random(in: 0.9...1.1),
            wanderPhaseX: Double.random(in: 0...(2 * .pi)),
            wanderPhaseY: Double.random(in: 0...(2 * .pi)),
            wanderAmpX: wanderAmpX,
            wanderAmpY: Double.random(in: 0.03...0.06) * (reduceMotion ? 0.3 : 1.0),
            pulsePeriod: original ? Double.random(in: 2.5...4.0) / speed
                : Double(Float.random(in: anatomy.pulse)) / speed.squareRoot(),
            pulsePhase0: Double.random(in: 0...(2 * .pi)),
            surgeAmplitude: reduceMotion || !original ? 0 : Double.random(in: 10...18),
            bellRadius: bellRadius,
            tentacleCount: tentacleCount,
            tentacleNodesPer: tentacleNodesPer,
            oralArmCount: oralArmCount,
            oralArmNodesPer: oralArmNodesPer,
            tentacleAnchorX: tentacleAnchors,
            oralArmAnchorX: armAnchors,
            colorIndex: Int.random(in: 0...7),
            visualDepth: visualDepth,
            shimmerTimes: shimmerTimes,
            shimmerDuration: 1.6,
            calmDrift: reduceMotion,
            tentacleNodes: [CGPoint](repeating: .zero, count: tentacleCount * tentacleNodesPer),
            oralArmNodes: [CGPoint](repeating: .zero, count: oralArmCount * oralArmNodesPer)
        )
    }
}
