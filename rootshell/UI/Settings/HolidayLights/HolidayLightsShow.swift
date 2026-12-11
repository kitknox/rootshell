//
//  HolidayLightsShow.swift
//  rootshell
//
//  The light show: a looping run of programs in the spirit of an
//  eight-function string controller, each cross-fading into the next.
//  Stateless, so a paused timeline costs nothing and resumes anywhere.
//

import Foundation

nonisolated enum HolidayLightsShow {
    enum Program: CaseIterable, Sendable {
        case steady, slowGlow, chase, twinkle, alternate, colorWaves, fill, sparkle

        var duration: Double {
            switch self {
            case .steady: 7
            case .slowGlow: 10.4
            case .chase: 12
            case .twinkle: 11
            case .alternate: 10.4
            case .colorWaves: 12
            case .fill: 12
            case .sparkle: 11
            }
        }
    }

    static let fade = 1.6
    static let cycle = Program.allCases.reduce(0) { $0 + $1.duration }
    private static let resting = 0.84

    /// Filament level for every bulb, 0 (dark) to 1 (full).
    static func levels(at time: Double, bulbs: [HolidayBulb]) -> [Double] {
        var local = time.truncatingRemainder(dividingBy: cycle)
        if local < 0 { local += cycle }
        let programs = Program.allCases
        var index = 0
        while index < programs.count - 1, local >= programs[index].duration {
            local -= programs[index].duration
            index += 1
        }
        let current = programs[index]
        let next = programs[(index + 1) % programs.count]
        // The next program runs its lead-in under the tail of this one.
        let blend = smooth((local - (current.duration - fade)) / fade)
        let count = bulbs.count
        return bulbs.indices.map { bulb in
            let seed = bulbs[bulb].seed
            let hue = bulbs[bulb].hue.rawValue
            var value = level(current, local, bulb, count, hue, seed)
            if blend > 0 {
                value += (level(next, local - current.duration, bulb, count, hue, seed) - value) * blend
            }
            return min(1, max(0, value))
        }
    }

    /// A full, steady strand without the moving highlights.
    static func steadyLevels(count: Int) -> [Double] {
        Array(repeating: resting, count: count)
    }

    private static func level(_ program: Program, _ time: Double, _ bulb: Int, _ count: Int, _ hue: Int, _ seed: Double) -> Double {
        let position = Double(bulb) / Double(count)
        switch program {
        case .steady:
            return resting

        case .slowGlow:
            let wave = 0.5 + 0.5 * cos(2 * .pi * (time / 5.2 - position))
            return 0.42 + 0.58 * wave

        case .chase:
            // Three comets circling: a quick rise as one arrives, a long tail behind.
            let behind = fraction(time * 0.42 - position * 3)
            let tail = exp(-behind * 3.4)
            let rise = smooth((behind - 0.9) / 0.1)
            return 0.32 + 0.68 * max(tail, rise)

        case .twinkle:
            // Independent glints over a steady bed of light.
            let slotLength = 1.6
            let shifted = time / slotLength + seed
            let slot = Int(shifted.rounded(.down))
            guard HolidayLightString.noise(bulb, slot &+ 1000) < 0.42 else { return 0.78 }
            let phase = shifted - Double(slot)
            return 0.78 + 0.22 * pow(sin(.pi * phase), 4)

        case .alternate:
            // Two circuits trading places, holding at each end.
            let swing = smooth((0.5 + 0.5 * sin(2 * .pi * time / 2.6) - 0.2) / 0.6)
            return 0.28 + 0.64 * (bulb % 2 == 0 ? swing : 1 - swing)

        case .colorWaves:
            // Each color swells in turn.
            let phase = fraction(time / 6 - Double(hue) / Double(HolidayBulbHue.allCases.count))
            let distance = min(phase, 1 - phase)
            return 0.32 + 0.68 * (1 - smooth((distance - 0.06) / 0.26))

        case .fill:
            // Fill the loop one by one, hold, then fade back to a warm idle.
            let on = smooth((time - 0.6 - position * 4.4) / 0.4)
            let off = smooth((time - 6.8 - position * 4.0) / 0.55)
            return 0.36 + 0.56 * on * (1 - off)

        case .sparkle:
            // Low embers with bulbs flaring: a fast strike, a slow fade.
            let slotLength = 1.15
            let shifted = time / slotLength + seed
            let slot = Int(shifted.rounded(.down))
            let phase = shifted - Double(slot)
            var flare = 0.0
            if HolidayLightString.noise(bulb, slot &+ 5000) < 0.3 {
                flare = max(flare, smooth(phase / 0.12) * exp(-max(0, phase - 0.12) * 2.6))
            }
            // The last slot's flare is still fading.
            if HolidayLightString.noise(bulb, slot &+ 4999) < 0.3 {
                flare = max(flare, exp(-(phase + 0.88) * 2.6))
            }
            return 0.40 + 0.60 * flare
        }
    }

    private static func smooth(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    private static func fraction(_ x: Double) -> Double {
        x - x.rounded(.down)
    }
}
