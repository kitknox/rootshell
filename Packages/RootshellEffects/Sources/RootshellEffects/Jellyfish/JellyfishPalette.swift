// JellyfishPalette.swift
// rootshell

import simd

/// One animal's colours in linear light. On a light theme they are the inks
/// it is printed with.
nonisolated struct JellyfishPalette: Sendable, Equatable {
    var gel: SIMD3<Float>
    var pigment: SIMD3<Float>
    var organ: SIMD3<Float>
    var spark: SIMD3<Float>

    static func linear(_ r: Double, _ g: Double, _ b: Double) -> SIMD3<Float> {
        func channel(_ v: Double) -> Float { Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) }
        return SIMD3(channel(r), channel(g), channel(b))
    }

}

extension JellyfishSpecies {
    /// The colours of the living animal.
    nonisolated var naturalPalette: JellyfishPalette {
        typealias P = JellyfishPalette
        switch self {
        case .seaNettle:
            return P(gel: P.linear(1.0, 0.82, 0.58), pigment: P.linear(0.78, 0.31, 0.05),
                     organ: P.linear(1.0, 0.80, 0.46), spark: P.linear(0.50, 0.86, 1.0))
        case .moonJelly:
            return P(gel: P.linear(0.66, 0.80, 1.0), pigment: P.linear(0.74, 0.62, 1.0),
                     organ: P.linear(1.0, 0.68, 0.86), spark: P.linear(0.62, 0.84, 1.0))
        case .crystalJelly:
            return P(gel: P.linear(0.56, 0.82, 1.0), pigment: P.linear(0.56, 0.78, 1.0),
                     organ: P.linear(0.70, 0.92, 1.0), spark: P.linear(0.26, 1.0, 0.60))
        case .crownJelly:
            return P(gel: P.linear(0.74, 0.62, 0.92), pigment: P.linear(0.92, 0.10, 0.16),
                     organ: P.linear(1.0, 0.46, 0.34), spark: P.linear(0.28, 0.66, 1.0))
        case .flowerHat:
            return P(gel: P.linear(0.80, 0.74, 1.0), pigment: P.linear(1.0, 0.38, 0.66),
                     organ: P.linear(0.80, 1.0, 0.52), spark: P.linear(0.56, 1.0, 0.36))
        }
    }
}

public nonisolated enum JellyfishColorMode: String, Codable, CaseIterable, Sendable {
    case moonJelly       // Pale blue-white
    case bioluminescent  // Cyan/teal glow
    case cosmic          // Violet/magenta
    case natural         // Each species' own colours
    case themeAdaptive   // Theme-tinted cyan on dark, indigo ink on light

    public var displayName: String {
        switch self {
        case .moonJelly: return String(localized: "Moon Jelly", bundle: .module, comment: "Jellyfish color mode: pale blue-white")
        case .bioluminescent: return String(localized: "Bioluminescent", bundle: .module, comment: "Jellyfish color mode: cyan-teal glow")
        case .cosmic: return String(localized: "Cosmic", bundle: .module, comment: "Jellyfish color mode: violet-magenta")
        case .natural: return String(localized: "Natural", bundle: .module, comment: "Jellyfish color mode: each species in its own colors")
        case .themeAdaptive: return String(localized: "Theme Adaptive", bundle: .module, comment: "Jellyfish color mode: adapts to light/dark theme")
        }
    }
}

/// Mixes a palette for every species. Works in sRGB, like the themes it draws on.
nonisolated struct JellyfishPaletteMixer {
    typealias RGB = SIMD3<Double>

    var mode: JellyfishColorMode
    var isLight: Bool
    /// The body tint for each hue variation, already legible on this theme.
    var tints: [RGB]
    /// The theme's ANSI colours.
    var theme: [RGB]

    func palettes() -> [[JellyfishPalette]] {
        JellyfishSpecies.allCases.map { species in tints.map { palette(species, tint: $0) } }
    }

    private func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a + (b - a) * t }
    private func ansi(_ index: Int, _ fallback: RGB) -> RGB { theme.indices.contains(index) ? theme[index] : fallback }

    /// Pastel themes wash out as light, so their colours are pushed off grey.
    private func vivid(_ c: RGB) -> RGB {
        let grey = RGB(repeating: 0.299 * c.x + 0.587 * c.y + 0.114 * c.z)
        return simd_clamp(mix(grey, c, isLight ? 1.15 : 1.7), RGB(repeating: 0.02), RGB(repeating: 1))
    }

    /// The theme colour nearest each animal's own marking.
    private func accent(_ species: JellyfishSpecies) -> RGB {
        let red = ansi(1, RGB(0.95, 0.45, 0.45)), yellow = ansi(3, RGB(0.95, 0.80, 0.55)), blue = ansi(4, RGB(0.50, 0.70, 1.0)), magenta = ansi(5, RGB(0.80, 0.60, 0.95))
        switch species {
        case .seaNettle: return isLight ? mix(red, yellow, 0.25) : mix(magenta, red, 0.45)
        case .moonJelly, .flowerHat: return magenta
        case .crystalJelly: return blue
        case .crownJelly: return red
        }
    }

    private func palette(_ species: JellyfishSpecies, tint: RGB) -> JellyfishPalette {
        let white = RGB(1, 1, 1), black = RGB(0, 0, 0)
        var gel = tint, pigment = tint, organ = tint, spark = tint
        let own = species.naturalPalette
        switch mode {
        case .natural:
            guard isLight else { return own }
            // Printed, the living colours need more ink.
            func ink(_ c: SIMD3<Float>, _ depth: Float) -> SIMD3<Float> { c * depth }
            return JellyfishPalette(gel: ink(own.gel, 0.42), pigment: ink(own.pigment, 0.5), organ: ink(own.organ, 0.4), spark: ink(own.spark, 0.4))
        case .moonJelly:
            pigment = mix(tint, RGB(0.66, 0.60, 0.98), 0.55)
            organ = mix(tint, RGB(1.0, 0.76, 0.90), 0.65)
            spark = mix(tint, RGB(0.55, 0.86, 1.0), 0.6)
        case .bioluminescent:
            pigment = mix(tint, RGB(0.10, 0.45, 0.95), 0.65)
            organ = mix(tint, RGB(0.62, 1.0, 0.84), 0.6)
            spark = mix(tint, RGB(0.42, 1.0, 0.92), 0.7)
        case .cosmic:
            pigment = mix(tint, RGB(0.96, 0.24, 0.70), 0.65)
            organ = mix(tint, RGB(0.62, 0.80, 1.0), 0.6)
            spark = mix(tint, RGB(0.45, 0.92, 1.0), 0.75)
        case .themeAdaptive:
            pigment = mix(tint, vivid(accent(species)), isLight ? 0.72 : 0.92)
            organ = mix(vivid(accent(species)), white, isLight ? 0 : 0.30)
            // Teal gel under a warm marking would grey it, so the gel leans the same way.
            if !isLight { gel = mix(vivid(tint), pigment, species == .seaNettle ? 0.34 : 0.10) }
            spark = mix(ansi(2, RGB(0.6, 1, 0.7)), ansi(6, RGB(0.5, 0.95, 1)), species == .crystalJelly || species == .flowerHat ? 0.25 : 0.8)
        }
        if isLight {
            pigment = mix(pigment, black, 0.12); organ = mix(organ, black, 0.2); spark = mix(spark, black, 0.3)
        }
        gel = mix(gel, black, isLight ? 0.05 : 0)
        func linear(_ c: RGB) -> SIMD3<Float> { JellyfishPalette.linear(c.x, c.y, c.z) }
        return JellyfishPalette(gel: linear(gel), pigment: linear(pigment), organ: linear(organ), spark: linear(spark))
    }
}
