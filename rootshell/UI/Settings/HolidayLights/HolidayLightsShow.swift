//
//  HolidayLightsShow.swift
//  rootshell
//
//  The light show: a looping run of programs in the spirit of an
//  eight-function string controller, each cross-fading into the next. The
//  controller is stateless, so it can pause and resume anywhere; the
//  filaments it drives take a moment to heat and longer to cool.
//

import Foundation
import simd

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
    static let resting = 0.86

    /// Power to every lamp, 0 (dark) to 1 (full).
    static func levels(at time: Double, lamps: [HolidayLamp]) -> [Double] {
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
        return lamps.indices.map { lamp in
            var value = level(current, local, lamp, lamps)
            if blend > 0 { value += (level(next, local - current.duration, lamp, lamps) - value) * blend }
            return min(1, max(0, value))
        }
    }

    // MARK: Switching on

    /// How long the string takes to come alight after it appears.
    static let opening = 1.7

    /// The lamps catch from the bottom up both sides, each flaring as its
    /// cold filament draws its first current.
    static func strike(at time: Double, lamp: HolidayLamp) -> Double {
        guard time < opening else { return 1 }
        let rise = 0.5 - Double(lamp.anchor.y) / HolidayLightString.logoSide
        let since = time - 0.12 - rise * 0.75 - lamp.seed * 0.12
        guard since > 0 else { return 0 }
        return smooth(since / 0.10) * (1 + 0.42 * exp(-since * 6))
    }

    // MARK: Programs

    private static func level(_ program: Program, _ time: Double, _ lamp: Int, _ lamps: [HolidayLamp]) -> Double {
        let position = Double(lamp) / Double(lamps.count)
        let seed = lamps[lamp].seed
        switch program {
        case .steady:
            return resting

        case .slowGlow:
            let wave = 0.5 + 0.5 * cos(2 * .pi * (time / 5.2 - position))
            return 0.26 + 0.70 * wave

        case .chase:
            // Three comets circling: a quick rise as one arrives, a long tail behind.
            let behind = fraction(time * 0.42 - position * 3)
            let tail = exp(-behind * 3.4)
            let rise = smooth((behind - 0.9) / 0.1)
            return 0.16 + 0.84 * max(tail, rise)

        case .twinkle:
            // Independent glints over a steady bed of light.
            let slotLength = 1.6
            let shifted = time / slotLength + seed
            let slot = Int(shifted.rounded(.down))
            guard HolidayLightString.noise(lamp, slot &+ 1000) < 0.42 else { return 0.62 }
            let phase = shifted - Double(slot)
            return 0.62 + 0.38 * pow(sin(.pi * phase), 4)

        case .alternate:
            // Two circuits trading places, holding at each end.
            let swing = smooth((0.5 + 0.5 * sin(2 * .pi * time / 2.6) - 0.2) / 0.6)
            return 0.12 + 0.80 * (lamp % 2 == 0 ? swing : 1 - swing)

        case .colorWaves:
            // Each color swells in turn.
            let phase = fraction(time / 6 - Double(lamps[lamp].color.rawValue) / Double(HolidayLampColor.allCases.count))
            let distance = min(phase, 1 - phase)
            return 0.20 + 0.80 * (1 - smooth((distance - 0.06) / 0.26))

        case .fill:
            // Fill the loop one by one, hold, then empty it the same way.
            let on = smooth((time - 0.6 - position * 4.4) / 0.22)
            let off = smooth((time - 6.8 - position * 4.0) / 0.4)
            return 0.14 + 0.78 * on * (1 - off)

        case .sparkle:
            // Low embers with lamps flaring: a fast strike, a slow fade.
            let slotLength = 1.15
            let shifted = time / slotLength + seed
            let slot = Int(shifted.rounded(.down))
            let phase = shifted - Double(slot)
            var flare = 0.0
            if HolidayLightString.noise(lamp, slot &+ 5000) < 0.3 {
                flare = max(flare, smooth(phase / 0.12) * exp(-max(0, phase - 0.12) * 2.6))
            }
            // The last slot's flare is still fading.
            if HolidayLightString.noise(lamp, slot &+ 4999) < 0.3 {
                flare = max(flare, exp(-(phase + 0.88) * 2.6))
            }
            return 0.24 + 0.76 * flare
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

/// The string's filaments, following the controller.
nonisolated struct HolidayFilaments: Equatable, Sendable {
    private var heat: [Double]

    init(count: Int) { heat = Array(repeating: 0, count: count) }

    mutating func settle(toward power: [Double], over seconds: Double) {
        for index in heat.indices {
            let change = power[index] - heat[index]
            heat[index] += change * (1 - exp(-seconds / (change > 0 ? 0.045 : 0.13)))
            if abs(power[index] - heat[index]) < 0.002 { heat[index] = power[index] }
        }
    }

    /// Light by channel at 1 for a lamp at full power. A cooler filament is redder as well as dimmer.
    var light: [SIMD3<Float>] {
        heat.map { heat in SIMD3(Float(pow(heat, 1.45)), Float(pow(heat, 1.95)), Float(pow(heat, 2.5))) }
    }
}
