//
//  LunarLanternsModel.swift
//  rootshell
//
//  The Lunar New Year rig around the Settings logo: a red cord strung
//  above it, a silk lantern hanging at each side, the gold paper cuts on
//  their faces, and for the Lantern Festival the sky lanterns rising
//  behind it. Every moving part is a function of time.
//

import SwiftUI

/// Design space: the logo sits centered on a square stage, the origin at its middle.
nonisolated enum LanternStage {
    static let iconSide = 144.0
    static let side = 400.0

    static var icon: Path {
        Path(roundedRect: CGRect(x: -iconSide / 2, y: -iconSide / 2, width: iconSide, height: iconSide),
             cornerRadius: iconSide * 0.2237, style: .continuous)
    }

    /// Where each lantern's cord ties onto the line, left then right.
    static let pivots = [CGPoint(x: -115, y: -98), CGPoint(x: 115, y: -98)]

    /// The line the lanterns hang from: in from the left, sagging between them, out to the right.
    static func cord() -> [CGPoint] {
        let left = pivots[0], right = pivots[1]
        var points: [CGPoint] = []
        func swag(from a: CGPoint, to b: CGPoint, sag: Double, steps: Int) {
            for step in 0...steps {
                let t = Double(step) / Double(steps)
                let dip = 4 * t * (1 - t) * sag
                points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + dip))
            }
        }
        swag(from: CGPoint(x: -210, y: -126), to: left, sag: 5, steps: 12)
        swag(from: left, to: right, sag: 11, steps: 28)
        swag(from: right, to: CGPoint(x: 210, y: -126), sag: 5, steps: 12)
        return points
    }
}

/// One silk lantern, in its own space: the cord ties on at the origin and it hangs along +y.
nonisolated enum LanternShape {
    static let drop = 20.0
    static let knot = 8.0
    static let capTop = drop
    static let capHeight = 4.6
    static let capRadius = 10.0
    static let bodyCenter = drop + capHeight + 18.5
    static let bodyRadiusX = 24.0
    static let bodyRadiusY = 20.5
    static let bottomCap = bodyCenter + bodyRadiusY - 3.2
    static let bottomCapRadius = 8.6
    static let bead = bottomCap + capHeight + 2.2
    static let tasselLength = 30.0

    static var body: Path {
        Path(ellipseIn: CGRect(x: -bodyRadiusX, y: bodyCenter - bodyRadiusY, width: bodyRadiusX * 2, height: bodyRadiusY * 2))
    }

    /// Half the width of the body at height `y`.
    static func halfWidth(at y: Double) -> Double {
        let v = (y - bodyCenter) / bodyRadiusY
        return bodyRadiusX * max(0, 1 - v * v).squareRoot()
    }
}

/// Gold paper cuts for the lantern faces, in a 100 by 80 box, facing right.
nonisolated enum PaperCut {
    static let box = CGSize(width: 100, height: 80)

    static func motif(for sign: ZodiacSign) -> Path {
        switch sign {
        case .goat: goat()
        default: blossom()
        }
    }

    /// A goat in the folk paper-cut style: chunky, horn swept back, crescents cut into its coat.
    static func goat() -> Path {
        func ellipse(_ center: CGPoint, _ rx: Double, _ ry: Double, turn: Double = 0) -> Path {
            Path(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2))
                .applying(CGAffineTransform(rotationAngle: turn).concatenating(CGAffineTransform(translationX: center.x, y: center.y)))
        }
        func leg(_ x: Double, _ top: Double, lean: Double) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: x - 2.6, y: top))
            path.addLine(to: CGPoint(x: x + 2.6, y: top))
            path.addLine(to: CGPoint(x: x + 1.7 + lean, y: 72))
            path.addLine(to: CGPoint(x: x + 2.4 + lean, y: 76))
            path.addLine(to: CGPoint(x: x - 2.2 + lean, y: 76))
            path.addLine(to: CGPoint(x: x - 1.7 + lean, y: 72))
            path.closeSubpath()
            return path
        }

        var neck = Path()
        neck.move(to: CGPoint(x: 57, y: 40))
        neck.addQuadCurve(to: CGPoint(x: 70, y: 20), control: CGPoint(x: 63, y: 26))
        neck.addLine(to: CGPoint(x: 82, y: 22))
        neck.addQuadCurve(to: CGPoint(x: 73, y: 52), control: CGPoint(x: 78, y: 40))
        neck.closeSubpath()

        // Swept back over the neck, thick at the root and tapering to a point.
        var horn = Path()
        horn.move(to: CGPoint(x: 79, y: 18))
        horn.addQuadCurve(to: CGPoint(x: 56, y: 17), control: CGPoint(x: 72, y: -1))
        horn.addQuadCurve(to: CGPoint(x: 72, y: 20), control: CGPoint(x: 67, y: 7))
        horn.closeSubpath()

        var beard = Path()
        beard.move(to: CGPoint(x: 80, y: 30))
        beard.addLine(to: CGPoint(x: 86, y: 31))
        beard.addQuadCurve(to: CGPoint(x: 82, y: 40), control: CGPoint(x: 85, y: 36))
        beard.addQuadCurve(to: CGPoint(x: 80, y: 30), control: CGPoint(x: 80, y: 35))
        beard.closeSubpath()

        var tail = Path()
        tail.move(to: CGPoint(x: 22, y: 42))
        tail.addQuadCurve(to: CGPoint(x: 15, y: 34), control: CGPoint(x: 15, y: 40))
        tail.addQuadCurve(to: CGPoint(x: 24, y: 38), control: CGPoint(x: 20, y: 34))
        tail.closeSubpath()

        var shape = ellipse(CGPoint(x: 46, y: 47), 26, 13)
            .union(neck)
            .union(ellipse(CGPoint(x: 80, y: 24.5), 9.5, 6.6, turn: .pi * 0.24))
            .union(horn)
            .union(ellipse(CGPoint(x: 66, y: 26), 6.5, 2.4, turn: .pi * 0.92))
            .union(beard)
            .union(tail)
        for (x, lean) in [(29.0, -1.5), (37.0, 0.5), (60.0, 0.8), (68.0, 2.0)] {
            shape = shape.union(leg(x, 54, lean: lean))
        }

        // The cuts: an eye, ridges across the horn, crescents through the coat, and a curl on the haunch.
        var cuts = ellipse(CGPoint(x: 80.5, y: 22), 1.4, 1.4)
        for (at, turn) in [(CGPoint(x: 70, y: 11), 0.15), (CGPoint(x: 64, y: 11.5), -0.25)] {
            cuts = cuts.union(ellipse(at, 1.9, 0.55, turn: .pi * (0.5 + turn)))
        }
        for (center, radius) in [(CGPoint(x: 52, y: 47), 8.0), (CGPoint(x: 38, y: 48), 7.0)] {
            let crescent = ellipse(center, radius, radius)
                .subtracting(ellipse(CGPoint(x: center.x + 2.2, y: center.y - 1.6), radius - 0.6, radius - 0.6))
            cuts = cuts.union(crescent)
        }
        let curl = ellipse(CGPoint(x: 28, y: 46), 4, 4).subtracting(ellipse(CGPoint(x: 29.4, y: 45), 3.1, 3.1))
        cuts = cuts.union(curl)
        // A row of little notches along the back, the way folk cuts trim an edge.
        for index in 0..<5 {
            let x = 31.0 + Double(index) * 6
            let edge = 34.4 + abs(Double(index) - 2) * 0.35
            var notch = Path()
            notch.move(to: CGPoint(x: x - 1.1, y: edge))
            notch.addLine(to: CGPoint(x: x + 1.1, y: edge))
            notch.addLine(to: CGPoint(x: x, y: edge + 2.6))
            notch.closeSubpath()
            cuts = cuts.union(notch)
        }
        return shape.subtracting(cuts)
    }

    /// A five-petal plum blossom, for years whose animal has no cut of its own.
    static func blossom() -> Path {
        let center = CGPoint(x: 50, y: 40)
        var shape = Path()
        for petal in 0..<5 {
            let angle = -Double.pi / 2 + Double(petal) * 2 * .pi / 5
            let at = CGPoint(x: center.x + cos(angle) * 15, y: center.y + sin(angle) * 15)
            shape = shape.union(Path(ellipseIn: CGRect(x: at.x - 13.5, y: at.y - 13.5, width: 27, height: 27)))
        }
        var cuts = Path(ellipseIn: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12))
            .subtracting(Path(ellipseIn: CGRect(x: center.x - 3.2, y: center.y - 3.2, width: 6.4, height: 6.4)))
        for petal in 0..<5 {
            let angle = -Double.pi / 2 + Double(petal) * 2 * .pi / 5
            // A notch at each petal tip and a stamen line toward the middle.
            let tip = CGPoint(x: center.x + cos(angle) * 28.5, y: center.y + sin(angle) * 28.5)
            var notch = Path()
            notch.move(to: CGPoint(x: tip.x + cos(angle + 1.9) * 3.4, y: tip.y + sin(angle + 1.9) * 3.4))
            notch.addLine(to: CGPoint(x: center.x + cos(angle) * 23, y: center.y + sin(angle) * 23))
            notch.addLine(to: CGPoint(x: tip.x + cos(angle - 1.9) * 3.4, y: tip.y + sin(angle - 1.9) * 3.4))
            notch.closeSubpath()
            var stamen = Path()
            stamen.move(to: CGPoint(x: center.x + cos(angle + 0.63) * 9, y: center.y + sin(angle + 0.63) * 9))
            stamen.addLine(to: CGPoint(x: center.x + cos(angle + 0.63) * 17, y: center.y + sin(angle + 0.63) * 17))
            cuts = cuts.union(notch).union(stamen.strokedPath(StrokeStyle(lineWidth: 1.6, lineCap: .round)))
            let dot = CGPoint(x: center.x + cos(angle + 0.63) * 19.5, y: center.y + sin(angle + 0.63) * 19.5)
            cuts = cuts.union(Path(ellipseIn: CGRect(x: dot.x - 1.8, y: dot.y - 1.8, width: 3.6, height: 3.6)))
        }
        return shape.subtracting(cuts)
    }
}

/// A paper sky lantern rising behind the logo on the Lantern Festival.
nonisolated struct SkyLantern: Sendable {
    /// Show time it comes into view, and seconds it takes to cross.
    let start: Double
    let duration: Double
    let x: Double
    /// 0 is far and faint, 1 is near.
    let depth: Double
    let seed: Int

    static let bottom = 124.0
    static let top = -132.0
    static let slot = 1.25
    /// Seconds of head start, so Settings opens on a sky already filling rather than an empty one.
    static let lead = 14.0

    /// Farthest from the logo's middle a lantern may stray, side to side.
    static let reach = 140.0

    /// How fast the breeze carries a lantern sideways; nearer ones move faster across the view.
    static func drift(_ depth: Double) -> Double { 2.4 * (0.4 + depth) }

    /// Height of the paper shell, in points.
    var height: Double { 6 + 12 * depth }

    /// Every lantern in the air at `time`.
    static func flying(at time: Double) -> [SkyLantern] {
        let newest = Int((time / slot).rounded(.down))
        var lanterns: [SkyLantern] = []
        // The slowest crossing is about 30 seconds.
        for index in max(-30, newest - 30)...newest {
            func roll(_ salt: Int) -> Double { noise(index, salt) }
            guard roll(1) < 0.78 else { continue }
            let depth = pow(roll(2), 1.4)
            let speed = 7 + 11 * depth
            let duration = (bottom - top) / speed
            // Start far enough upwind that the breeze never carries it past the card's edge.
            let x = -reach + roll(4) * (2 * reach - drift(depth) * duration)
            let lantern = SkyLantern(start: (Double(index) + roll(3) * 0.8) * slot, duration: duration, x: x, depth: depth, seed: index)
            if lantern.start <= time, time < lantern.start + lantern.duration {
                lanterns.append(lantern)
            }
        }
        // Far ones first, so near ones pass in front.
        return lanterns.sorted { $0.depth < $1.depth }
    }

    /// Where it is `time` into the show, and how much it leans.
    func place(at time: Double) -> (point: CGPoint, lean: Double) {
        let age = time - start
        let rise = age / duration
        let sway = sin(age * (0.9 + 0.5 * Self.noise(seed, 5)) + Self.noise(seed, 6) * 6)
        let x = self.x + Self.drift(depth) * age + 3.5 * sway * (0.5 + depth)
        return (CGPoint(x: x, y: Self.bottom + (Self.top - Self.bottom) * rise), 0.06 * sway)
    }

    /// Repeatable noise in 0..<1.
    static func noise(_ a: Int, _ b: Int) -> Double {
        var x = UInt64(bitPattern: Int64(a)) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(bitPattern: Int64(b)) &* 0xC2B2_AE3D_27D4_EB4F
        x ^= x >> 31
        x = x &* 0xD6E8_FEB8_6659_FD93
        x ^= x >> 29
        return Double(x & 0xFF_FFFF) / Double(0x100_0000)
    }
}
