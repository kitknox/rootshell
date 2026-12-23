// SolarStarField.swift
// rootshell

import Foundation

nonisolated enum SolarStarField {
    static func vector(rightAscension: Double, declination: Double) -> SIMD3<Float> {
        let ra = rightAscension * .pi / 180, dec = declination * .pi / 180
        return SIMD3(Float(cos(dec) * cos(ra)), Float(cos(dec) * sin(ra)), Float(sin(dec)))
    }

    /// The catalogue's bright stars, then a seeded field of fainter ones that
    /// thickens toward the Milky Way.
    @MainActor static func records(count: Int = 4_200) -> [SolarStar] {
        var records: [SolarStar] = []
        records.reserveCapacity(count)
        var state: UInt64 = 0x50A7_57A2
        func unit() -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
        func add(_ v: SIMD3<Float>, _ magnitude: Double, _ spectral: SpectralClass) {
            let c = spectral.color
            // Catalogue tints are for discs; points look right a little paler.
            let tint = SIMD3<Float>(Float(c.r), Float(c.g), Float(c.b)) * 0.8 + 0.2
            records.append(SolarStar(equatorial: solarV4(v, Float(magnitude)), color: solarV4(tint, Float(unit()))))
        }
        var seen: Set<String> = []
        for star in StarCatalog.shared.allStars where seen.insert("\((star.ra * 5).rounded()),\((star.dec * 5).rounded())").inserted {
            add(vector(rightAscension: star.ra, declination: star.dec), star.magnitude, star.spectralClass)
        }
        let classes: [(SpectralClass, Double)] = [(.B, 0.12), (.A, 0.34), (.F, 0.52), (.G, 0.70), (.K, 0.92), (.M, 1)]
        let pole = vector(rightAscension: 192.859, declination: 27.128)
        // Star counts grow about threefold a magnitude.
        let span = pow(10, 0.48 * 3.5) - 1
        while records.count < count {
            let z = unit() * 2 - 1, angle = unit() * 2 * .pi, r = (1 - z * z).squareRoot()
            let v = SIMD3<Float>(Float(r * cos(angle)), Float(r * sin(angle)), Float(z))
            let latitude = Double(asin(min(max(v.dot(pole), -1), 1)))
            guard unit() < 0.30 + 0.70 * exp(-pow(latitude / 0.28, 2)) else { continue }
            let pick = unit()
            add(v, 2.9 + log10(1 + unit() * span) / 0.48, classes.first { pick < $0.1 }?.0 ?? .G)
        }
        return records
    }
}
