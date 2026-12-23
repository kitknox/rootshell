// AquariumDestination.swift
// rootshell

import Foundation
import simd

/// One place on the reef in its own light. Everything about the scene that is not
/// a setting grows from this value, so equal destinations look the same.
nonisolated struct AquariumDestination: Equatable, Sendable {
    enum Site: Int, CaseIterable, Sendable {
        /// Two coral heads around open sand; a wall falling away to one side; a
        /// swim-through; coral towers; a kelp forest; a shallow seagrass lagoon.
        case garden, wall, arch, pinnacles, forest, lagoon
    }
    var site: Site
    var seed: UInt64

    /// How this place bends the light the settings ask for.
    struct Mood: Sendable {
        var sunSide: Float          // added to the light direction
        var sunHeight: Float        // forward tilt of the light
        var strength: Float
        var tint: SIMD3<Float>      // on the sunlight
        var water: SIMD3<Float>     // on the water color
        var haze: Float
        var shafts: Float
    }

    var mood: Mood {
        var place = AquariumRandom(seed: seed ^ 0x11_6417)
        // Low sun is warm and slants; high sun is white and falls almost straight down.
        let arc = cos(place.range(0, 2 * .pi)), low = abs(arc)
        var mood = Mood(sunSide: arc * 0.72, sunHeight: place.range(0.42, 0.86), strength: 1.08 - 0.20 * low,
                        tint: simd_mix(SIMD3(0.98, 1, 1.04), SIMD3(1.08, 0.95, 0.76), SIMD3(repeating: low)),
                        water: .one, haze: place.range(0.82, 1.22), shafts: place.range(0.75, 1.35))
        // Each place has its own water, from green shallows to blue drop-offs.
        let teal = SIMD3<Float>(1.05, 1.24, 0.92), indigo = SIMD3<Float>(1.0, 0.72, 1.12), jade = SIMD3<Float>(1.30, 1.18, 0.66)
        let drift = place.range(0, 1)
        switch site {
        case .garden: mood.water = simd_mix(.one, drift < 0.5 ? teal : indigo, SIMD3(repeating: abs(drift - 0.5)))
        case .wall: mood.water = simd_mix(.one, indigo, SIMD3(repeating: 0.55 + 0.45 * drift)); mood.haze *= 0.88
        case .arch: mood.water = simd_mix(teal, indigo, SIMD3(repeating: drift))
        case .pinnacles: mood.water = simd_mix(.one, indigo, SIMD3(repeating: drift * 0.7)); mood.haze *= 1.10
        case .forest: mood.water = simd_mix(teal, jade, SIMD3(repeating: 0.35 + 0.65 * drift)); mood.shafts *= 1.45; mood.haze *= 1.12
        case .lagoon: mood.water = simd_mix(SIMD3(0.90, 1.42, 1.02), SIMD3(1.10, 1.70, 1.04), SIMD3(repeating: drift)) * 1.22; mood.strength *= 1.12; mood.haze *= 0.80
        }
        return mood
    }

    /// Share of the plant setting that goes to kelp here, and to seagrass.
    var kelp: Float {
        switch site {
        case .garden: return 0.80
        case .wall: return 0.42
        case .arch: return 0.55
        case .pinnacles: return 0.50
        case .forest: return 1.75
        case .lagoon: return 0.16
        }
    }
    var seagrass: Float {
        switch site {
        case .lagoon: return 1
        case .forest: return 0.35
        case .garden, .arch: return 0.22
        case .wall, .pinnacles: return 0
        }
    }
}

extension AquariumDestination {
    /// This launch's reef, the same in every view and for as long as the app runs.
    @MainActor static let current: Self = {
        let key = "aquariumLastSite", defaults = UserDefaults.standard
        let here = random(seed: .random(in: 0...UInt64.max), avoiding: defaults.object(forKey: key) as? Int)
        defaults.set(here.site.rawValue, forKey: key)
        return here
    }()

    /// Anywhere but the site the last launch showed.
    static func random(seed: UInt64, avoiding last: Int?) -> Self {
        var random = AquariumRandom(seed: seed)
        let sites = Site.allCases.filter { $0.rawValue != last }
        return Self(site: sites[Int(random.next() % UInt64(sites.count))], seed: seed)
    }
}
