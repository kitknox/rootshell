// ButterflyPigments.swift
// rootshell

import Foundation
import simd

/// The colours one butterfly is painted with, as linear RGB.
nonisolated struct ButterflyPigments: Equatable, Sendable {
    var ground: SIMD3<Float>
    var second: SIMD3<Float>
    var dark: SIMD3<Float>
    var light: SIMD3<Float>
    var accent: SIMD3<Float>
    var sheen: SIMD3<Float>

    private init(srgb ground: SIMD3<Float>, _ second: SIMD3<Float>, _ dark: SIMD3<Float>,
                 _ light: SIMD3<Float>, _ accent: SIMD3<Float>, _ sheen: SIMD3<Float>) {
        self.ground = Self.linear(ground); self.second = Self.linear(second)
        self.dark = Self.linear(dark); self.light = Self.linear(light)
        self.accent = Self.linear(accent); self.sheen = Self.linear(sheen)
    }

    static func natural(_ species: ButterflySpecies) -> Self {
        switch species {
        case .monarch:
            Self(srgb: [0.93, 0.43, 0.06], [0.98, 0.77, 0.47], [0.075, 0.05, 0.045], [0.98, 0.96, 0.90], [0.55, 0.30, 0.12], [0.60, 0.66, 0.80])
        case .morpho:
            Self(srgb: [0.05, 0.31, 0.86], [0.09, 0.60, 0.98], [0.045, 0.04, 0.06], [0.93, 0.95, 0.98], [0.43, 0.30, 0.20], [0.14, 0.56, 1.0])
        case .glasswing:
            Self(srgb: [0.55, 0.33, 0.15], [0.80, 0.60, 0.35], [0.15, 0.085, 0.055], [0.97, 0.97, 0.95], [0.84, 0.39, 0.11], [0.80, 0.90, 1.0])
        case .swallowtail:
            Self(srgb: [0.97, 0.79, 0.19], [0.99, 0.91, 0.55], [0.06, 0.05, 0.05], [0.98, 0.97, 0.93], [0.93, 0.46, 0.12], [0.20, 0.43, 0.88])
        case .peacock:
            Self(srgb: [0.68, 0.18, 0.08], [0.96, 0.80, 0.46], [0.08, 0.05, 0.06], [0.91, 0.89, 0.87], [0.45, 0.33, 0.24], [0.38, 0.48, 0.94])
        case .admiral:
            Self(srgb: [0.92, 0.29, 0.09], [0.95, 0.66, 0.45], [0.09, 0.065, 0.06], [0.97, 0.96, 0.95], [0.45, 0.31, 0.20], [0.33, 0.51, 0.92])
        case .blue:
            Self(srgb: [0.35, 0.45, 0.95], [0.56, 0.67, 1.0], [0.07, 0.07, 0.11], [0.96, 0.96, 0.97], [0.55, 0.46, 0.36], [0.55, 0.66, 1.0])
        }
    }

    /// The same wing painted from a theme color, given as OkLab.
    static func themed(_ species: ButterflySpecies, ground lab: SIMD3<Float>, partner: SIMD3<Float>) -> Self {
        var pigments = natural(species)
        func paint(_ lab: SIMD3<Float>, light: Float, chroma: Float, turn: Float = 0) -> SIMD3<Float> {
            let hue = atan2(lab.z, lab.y) + turn
            let c = max(simd_length(SIMD2(lab.y, lab.z)), 0.10) * chroma
            return oklabToLinear(SIMD3(light, cos(hue) * c, sin(hue) * c))
        }
        // The new ground keeps the species' own depth, so an orange pattern
        // stays readable in any hue.
        pigments.ground = paint(lab, light: 0.66, chroma: 1.25)
        pigments.second = paint(lab, light: 0.86, chroma: 0.75, turn: 0.22)
        pigments.accent = paint(partner, light: 0.55, chroma: 0.9)
        pigments.sheen = paint(partner, light: 0.70, chroma: 1.2)
        if species == .morpho || species == .blue {
            pigments.sheen = paint(lab, light: 0.74, chroma: 1.35)
        }
        return pigments
    }

    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func f(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return SIMD3(f(c.x), f(c.y), f(c.z))
    }

    static func oklab(srgb: SIMD3<Float>) -> SIMD3<Float> {
        let c = linear(srgb)
        let l = cbrt(0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z)
        let m = cbrt(0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z)
        let s = cbrt(0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z)
        return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                     1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                     0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    static func oklabToLinear(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        let l = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
        let m = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
        let s = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        let l3 = l * l * l, m3 = m * m * m, s3 = s * s * s
        let r = 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3
        let g = -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3
        let b = -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
        return simd_clamp(SIMD3(r, g, b), .zero, .one)
    }
}
