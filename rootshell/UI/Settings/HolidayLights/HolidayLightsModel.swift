//
//  HolidayLightsModel.swift
//  rootshell
//
//  The string of C9 bulbs wrapped around the Settings logo: where each socket
//  clips on, which way its bulb leans, and the wire between them.
//

import SwiftUI

nonisolated enum HolidayBulbHue: Int, CaseIterable, Sendable {
    case red, green, gold, blue, pearl

    /// Glass at full brightness.
    var lit: PreviewRGB {
        switch self {
        case .red: PreviewRGB(1, 0.08, 0.15)
        case .green: PreviewRGB(0.04, 0.88, 0.46)
        case .gold: PreviewRGB(1, 0.55, 0.045)
        case .blue: PreviewRGB(0.12, 0.50, 1)
        case .pearl: PreviewRGB(1, 0.84, 0.54)
        }
    }

    /// Unlit glass in room light.
    var glass: PreviewRGB { lit.mix(.black, 0.58) }
}

nonisolated struct HolidayBulb: Equatable, Sendable {
    /// Where the socket clips onto the wire.
    let anchor: CGPoint
    /// The way the bulb points, in radians (0 is right, a quarter turn is down).
    let angle: Double
    let hue: HolidayBulbHue
    /// Nearer bulbs draw a little larger.
    let scale: Double
    let seed: Double
}

nonisolated struct HolidayLightString: Equatable, Sendable {
    /// Design space: the logo sits centered with `margin` around it for bulbs and glow.
    static let iconSide = 144.0
    static let margin = 72.0
    static let side = iconSide + margin * 2

    let bulbs: [HolidayBulb]
    /// The wire's centerline, a closed loop.
    let wire: [CGPoint]

    static func make(count: Int = 20) -> HolidayLightString {
        // Space the glass evenly, then project back onto the bezel. Spacing
        // the sockets evenly instead leaves large gaps around the corners.
        let half = iconSide / 2 - 3.5
        let radius = 30.0
        let offset = 12.0
        let edge = 2 * (half - radius)
        let arc = Double.pi / 2 * (radius + offset)
        let total = 4 * (edge + arc)
        let spacing = total / Double(count)
        func socket(at distance: Double) -> (CGPoint, CGVector) {
            let (point, normal) = perimeter(distance, half: half + offset, radius: radius + offset)
            return (CGPoint(x: point.x - normal.dx * offset, y: point.y - normal.dy * offset), normal)
        }

        // A different jewel at each corner, with warm whites between colors.
        let hues: [HolidayBulbHue] = [
            .red, .pearl, .green, .gold, .red,
            .blue, .pearl, .red, .gold, .blue,
            .green, .pearl, .blue, .red, .green,
            .gold, .blue, .pearl, .green, .gold
        ]

        var distances: [Double] = []
        var bulbs: [HolidayBulb] = []
        for index in 0..<count {
            // Start on the top-right corner so every corner carries a bulb.
            let distance = edge + arc / 2 + Double(index) * spacing + (noise(index, 1) - 0.5) * 0.08 * spacing
            let (point, normal) = socket(at: distance)
            // Lean drifts along the string, so neighbors rarely tip into each other.
            var angle = atan2(normal.dy, normal.dx) + 0.12 * sin(Double(index) * 0.9 + 1) + (noise(index, 2) - 0.5) * 0.12
            // Gravity pulls sideways bulbs down.
            angle += 0.16 * cos(angle)
            bulbs.append(HolidayBulb(anchor: point, angle: angle, hue: hues[index % hues.count],
                                     scale: 0.95 + noise(index, 3) * 0.1, seed: noise(index, 4)))
            distances.append(distance)
        }

        var knots: [CGPoint] = []
        for index in 0..<count {
            let next = distances[(index + 1) % count] + (index + 1 == count ? total : 0)
            let (middle, normal) = socket(at: (distances[index] + next) / 2)
            // Slack between sockets bows out a little and hangs down.
            let slack = (noise(index, 5) - 0.4) * 2.2
            let sag = 0.6 + noise(index, 6) * 2.6
            knots.append(bulbs[index].anchor)
            knots.append(CGPoint(x: middle.x + normal.dx * slack, y: middle.y + normal.dy * slack + sag))
        }
        return HolidayLightString(bulbs: bulbs, wire: spline(through: knots, samples: 6))
    }

    /// A point `distance` clockwise along the rounded square from the start of
    /// its top edge, with the outward normal there.
    private static func perimeter(_ distance: Double, half: Double, radius: Double) -> (CGPoint, CGVector) {
        let edge = 2 * (half - radius)
        let arc = Double.pi / 2 * radius
        var remaining = distance.truncatingRemainder(dividingBy: 4 * (edge + arc))
        if remaining < 0 { remaining += 4 * (edge + arc) }
        let quarter = min(3, Int(remaining / (edge + arc)))
        remaining -= Double(quarter) * (edge + arc)

        // Solve on the top edge and its corner, then turn to the right side.
        var point: CGPoint
        var normal: CGVector
        if remaining < edge {
            point = CGPoint(x: -half + radius + remaining, y: -half)
            normal = CGVector(dx: 0, dy: -1)
        } else {
            let theta = -Double.pi / 2 + (remaining - edge) / radius
            point = CGPoint(x: half - radius + cos(theta) * radius, y: -half + radius + sin(theta) * radius)
            normal = CGVector(dx: cos(theta), dy: sin(theta))
        }
        for _ in 0..<quarter {
            point = CGPoint(x: -point.y, y: point.x)
            normal = CGVector(dx: -normal.dy, dy: normal.dx)
        }
        return (CGPoint(x: point.x + side / 2, y: point.y + side / 2), normal)
    }

    /// A closed Catmull-Rom curve through `knots`.
    private static func spline(through knots: [CGPoint], samples: Int) -> [CGPoint] {
        let count = knots.count
        var points: [CGPoint] = []
        points.reserveCapacity(count * samples)
        for index in 0..<count {
            let p0 = knots[(index + count - 1) % count], p1 = knots[index]
            let p2 = knots[(index + 1) % count], p3 = knots[(index + 2) % count]
            for step in 0..<samples {
                let t = Double(step) / Double(samples)
                func blend(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (3 * b - a - 3 * c + d) * t * t * t)
                }
                points.append(CGPoint(x: blend(p0.x, p1.x, p2.x, p3.x), y: blend(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        return points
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
