//
//  HolidayLightsModel.swift
//  rootshell
//
//  The string of C9 lamps wrapped around the Settings logo, as solids: where
//  each socket clips on, which way its lamp leans, and the cord between them.
//
//  Scene space is in points with the origin at the middle of the logo's face:
//  x right, y down, z out of the screen.
//

import CoreGraphics
import simd

nonisolated enum HolidayLampColor: Int, CaseIterable, Sendable {
    case red, green, gold, blue, clear

    /// What one pass through the wall of the glass lets by, in linear Display P3.
    var glass: SIMD3<Float> {
        switch self {
        case .red: SIMD3(0.94, 0.030, 0.022)
        case .green: SIMD3(0.030, 0.72, 0.085)
        case .gold: SIMD3(1.0, 0.27, 0.012)
        case .blue: SIMD3(0.022, 0.085, 0.98)
        case .clear: SIMD3(1.0, 0.66, 0.30)
        }
    }

    /// Evens out how bright the colors look beside each other.
    var power: Float {
        switch self {
        case .red: 1.25
        case .green: 0.95
        case .gold: 0.92
        case .blue: 1.7
        case .clear: 0.62
        }
    }
}

nonisolated struct HolidayLamp: Equatable, Sendable {
    /// Where the socket sits on the cord.
    let anchor: SIMD3<Float>
    /// The lamp's own axes: `axis` runs from socket to tip, `front` faces the viewer.
    let side: SIMD3<Float>
    let axis: SIMD3<Float>
    let front: SIMD3<Float>
    let color: HolidayLampColor
    let scale: Float
    let seed: Double
}

nonisolated struct HolidayLightString: Equatable, Sendable {
    static let logoSide = 144.0
    /// The logo sits centered with `margin` around it for lamps and glow.
    static let margin = 72.0
    static let side = logoSide + margin * 2
    /// The viewer's distance from the logo's face, for a gentle perspective.
    static let eye: Float = 560
    /// The row behind the logo.
    static let wall: Float = -9

    let lamps: [HolidayLamp]
    /// The cord's centerline, a closed loop; `w` is the distance along it.
    let cord: [SIMD4<Float>]
    let cordLength: Float

    static func make(count: Int = 20) -> HolidayLightString {
        // Space the glass evenly, then project back onto the bezel. Spacing
        // the sockets evenly instead leaves large gaps around the corners.
        let half = logoSide / 2 - 3.2
        let radius = 30.0
        let offset = 13.0
        let edge = 2 * (half - radius)
        let arc = Double.pi / 2 * (radius + offset)
        let total = 4 * (edge + arc)
        let spacing = total / Double(count)
        func socket(at distance: Double) -> (SIMD2<Double>, SIMD2<Double>) {
            let (point, normal) = perimeter(distance, half: half + offset, radius: radius + offset)
            return (point - normal * offset, normal)
        }

        let colors: [HolidayLampColor] = [
            .red, .clear, .green, .gold, .blue,
            .red, .green, .clear, .red, .gold,
            .blue, .green, .red, .clear, .blue,
            .gold, .green, .red, .blue, .gold
        ]

        var distances: [Double] = []
        var lamps: [HolidayLamp] = []
        for index in 0..<count {
            // Start on the top-right corner so every corner carries a lamp.
            let distance = edge + arc / 2 + (Double(index) + (noise(index, 1) - 0.5) * 0.26) * spacing
            let (point, normal) = socket(at: distance)
            // Lean drifts along the string, so neighbors rarely tip into each other.
            var angle = atan2(normal.y, normal.x) + 0.12 * sin(Double(index) * 1.7 + 1) + (noise(index, 2) - 0.5) * 0.44
            // Gravity pulls sideways lamps down.
            angle += 0.17 * cos(angle)
            // Some lie back against the wall, others lift toward the viewer.
            let lift = 0.10 + 0.46 * noise(index, 7)
            let axis = SIMD3(cos(angle) * cos(lift), sin(angle) * cos(lift), sin(lift))
            // Turn the filament about the lamp's axis, mostly broadside.
            let across = simd_normalize(simd_cross(axis, SIMD3(0, 0, 1)))
            let up = simd_cross(across, axis)
            let roll = (noise(index, 8) - 0.5) * 1.5
            let side = across * cos(roll) + up * sin(roll)
            let front = simd_cross(side, axis)
            lamps.append(HolidayLamp(anchor: SIMD3(Float(point.x), Float(point.y), 3.4), side: SIMD3<Float>(side),
                                     axis: SIMD3<Float>(axis), front: SIMD3<Float>(front), color: colors[index % colors.count],
                                     scale: Float(1.0 + noise(index, 3) * 0.08), seed: noise(index, 4)))
            distances.append(distance)
        }

        // The cord dips under each socket and bows loosely between them.
        var knots: [SIMD3<Double>] = []
        for index in 0..<count {
            let next = distances[(index + 1) % count] + (index + 1 == count ? total : 0)
            let anchor = lamps[index].anchor
            knots.append(SIMD3(Double(anchor.x), Double(anchor.y), 1.5))
            let (middle, normal) = socket(at: (distances[index] + next) / 2)
            let slack = (noise(index, 5) - 0.62) * 4.4
            let sag = 0.4 + noise(index, 6) * 2.4
            knots.append(SIMD3(middle.x + normal.x * slack, middle.y + normal.y * slack + sag, 1.9 + noise(index, 9) * 1.2))
        }
        let (cord, length) = spline(through: knots, samples: 8)
        return HolidayLightString(lamps: lamps, cord: cord, cordLength: length)
    }

    /// A point `distance` clockwise along the rounded square from the start of
    /// its top edge, with the outward normal there.
    private static func perimeter(_ distance: Double, half: Double, radius: Double) -> (SIMD2<Double>, SIMD2<Double>) {
        let edge = 2 * (half - radius)
        let arc = Double.pi / 2 * radius
        var remaining = distance.truncatingRemainder(dividingBy: 4 * (edge + arc))
        if remaining < 0 { remaining += 4 * (edge + arc) }
        let quarter = min(3, Int(remaining / (edge + arc)))
        remaining -= Double(quarter) * (edge + arc)

        // Solve on the top edge and its corner, then turn to the right side.
        var point: SIMD2<Double>
        var normal: SIMD2<Double>
        if remaining < edge {
            point = SIMD2(-half + radius + remaining, -half)
            normal = SIMD2(0, -1)
        } else {
            let theta = -Double.pi / 2 + (remaining - edge) / radius
            normal = SIMD2(cos(theta), sin(theta))
            point = SIMD2(half - radius, -half + radius) + normal * radius
        }
        for _ in 0..<quarter {
            point = SIMD2(-point.y, point.x)
            normal = SIMD2(-normal.y, normal.x)
        }
        return (point, normal)
    }

    /// A closed Catmull-Rom curve through `knots`.
    private static func spline(through knots: [SIMD3<Double>], samples: Int) -> ([SIMD4<Float>], Float) {
        let count = knots.count
        var points: [SIMD3<Double>] = []
        points.reserveCapacity(count * samples)
        for index in 0..<count {
            let a = knots[(index + count - 1) % count], b = knots[index]
            let c = knots[(index + 1) % count], d = knots[(index + 2) % count]
            for step in 0..<samples {
                let t = Double(step) / Double(samples)
                let linear = (c - a) * t
                let square = (2 * a - 5 * b + 4 * c - d) * (t * t)
                let cube = (3 * b - a - 3 * c + d) * (t * t * t)
                points.append(0.5 * (2 * b + linear + square + cube))
            }
        }
        var length = 0.0
        var cord: [SIMD4<Float>] = []
        for index in points.indices {
            cord.append(SIMD4(SIMD3<Float>(points[index]), Float(length)))
            length += simd_distance(points[index], points[(index + 1) % points.count])
        }
        return (cord, Float(length))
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
