// SolarSky.swift
// rootshell
// Where the sun and moon stand, how the scene is framed, and how much light
// comes through the air. Scene space: x right, y up, z away from the viewer.

import Foundation

nonisolated enum SolarMath {
    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    static func hash(_ n: Double) -> Double {
        let x = sin(n * 127.1 + 311.7) * 43758.5453
        return x - x.rounded(.down)
    }
    /// Smooth 0...1 noise with one new value per unit.
    static func noise(_ x: Double, seed: Double) -> Double {
        let i = x.rounded(.down)
        return mix(hash(i + seed * 57), hash(i + 1 + seed * 57), smoothstep(0, 1, x - i))
    }
}

/// A body's place on the solar graph's dial: rising at the left end of the arc,
/// highest in the middle, setting at the right, and carrying on underneath.
nonisolated struct SolarDial: Equatable, Sendable {
    /// 0 at rising, 1 at setting; below the horizon it runs past either end.
    var progress: Double
    /// Highest altitude of the day, in degrees.
    var culmination: Double

    init(altitude: Double, azimuth: Double, latitude: Double) {
        let rad = Double.pi / 180
        let a = altitude * rad, z = azimuth * rad, phi = min(max(latitude, -89.5), 89.5) * rad
        let sinDec = min(max(sin(a) * sin(phi) + cos(a) * cos(phi) * cos(z), -1), 1)
        let dec = asin(sinDec)
        let hour = atan2(-sin(z) * cos(a), sin(a) * cos(phi) - cos(a) * sin(phi) * cos(z))
        let rise = acos(min(max(-tan(phi) * tan(dec), -1), 1))
        let half = min(max(rise, 0.2), Double.pi - 0.2)
        if abs(hour) <= half {
            progress = (hour / half + 1) / 2
        } else {
            let past = (abs(hour) - half) / (Double.pi - half) * 0.5
            progress = hour > 0 ? 1 + past : -past
        }
        culmination = 90 - abs(phi - dec) / rad
    }
}

/// How the scene is framed: the horizon, the lens, and the dial's arc.
nonisolated struct SolarStage: Equatable, Sendable {
    let width: Double      // px
    let height: Double     // px above the keyboard
    let horizon: Double    // px from the top
    let focal: Double      // px
    let arcRadius: SIMD2<Double>
    let pointScale: Double
    private let fullHeight: Double

    static let horizonFraction = 0.865
    /// Eye height over the water, in metres.
    static let eyeHeight = 3.4

    /// `fullHeight` is the height without a keyboard. It alone sets the lens, so
    /// the scene slides up for a keyboard without zooming.
    init(width: Double, height: Double, fullHeight: Double? = nil, pointScale: Double) {
        self.width = max(width, 1)
        self.height = max(height, 1)
        self.fullHeight = max(fullHeight ?? height, 1)
        self.pointScale = pointScale
        horizon = (self.height * Self.horizonFraction).rounded()
        focal = max(self.width, self.fullHeight) * 0.66
        let across = self.width * 0.42
        arcRadius = SIMD2(across, min(horizon * 0.80, across * 1.5))
    }

    /// The same view with no keyboard, which takes in everything this one does.
    var whole: SolarStage { SolarStage(width: width, height: fullHeight, pointScale: pointScale) }

    /// A direction in the scene for a point on it, in px.
    func direction(_ p: SIMD2<Double>) -> SIMD3<Float> {
        SIMD3(Float((p.x - width / 2) / focal), Float((horizon - p.y) / focal), 1).normalized
    }

    /// Low winter suns ride a flatter arc than high summer ones.
    func position(on dial: SolarDial, altitude: Double) -> SIMD2<Double> {
        let lift = SolarMath.mix(0.58, 1, SolarMath.smoothstep(8, 68, dial.culmination))
        let angle = dial.progress * .pi
        var y = sin(angle) * arcRadius.y * lift
        // Near the poles the dial's day can disagree with a sun that never rises.
        if altitude < 0 { y = min(y, altitude * height * 0.006) }
        return SIMD2(width / 2 - cos(angle) * arcRadius.x, horizon - y)
    }
}

/// Air, cloud, and weather as the shaders want them.
nonisolated struct SolarMood: Equatable, Sendable {
    var aerosol = 1.0
    var hazeTint = SIMD3<Double>(1, 1, 1)
    var cumulus = 0.0
    var cumulusHeight = 1.2      // km
    var cumulusBase = 1.25       // km
    var density = 0.7
    var midSheet = 0.0           // altocumulus closed up into altostratus
    /// Whether the cover above was reported, not made up.
    var isReal = false
    var stratus = 0.0            // heaps melted into a sheet
    var altocumulus = 0.0
    var cirrus = 0.0
    var overcast = 0.0           // sunlight stopped by the deck
    var pallor = 0.0             // stops of light a thin, dry deck lets through
    var fog = 0.0
    var rain = 0.0
    var snow = 0.0
    var sleet = 0.0              // share falling as pellets
    var lightning = 0.0
    /// Scales the wind the user chose for the water.
    var wind = 1.0
    var breeze = 0.0             // the real wind, which slants the rain

    /// A sky of its own: slow, deterministic, never the same twice.
    init(date: Date, longitude: Double, night: Double) {
        let hours = date.timeIntervalSince1970 / 3600 + longitude / 15
        aerosol = Self.clarity(date: date, longitude: longitude)
        cumulus = (0.36 + 0.24 * SolarMath.noise(hours / 5, seed: 11)) * (1 - 0.35 * night)
        cumulusHeight = 0.9 + 1.0 * SolarMath.noise(hours / 7, seed: 17)
        altocumulus = max(0, SolarMath.noise(hours / 6, seed: 23) * 0.95 - 0.38) * (1 - 0.6 * night)
        cirrus = (0.34 + 0.30 * SolarMath.noise(hours / 8, seed: 31)) * (1 - 0.45 * night)
    }

    /// The sky outside.
    init(weather w: SolarWeather, date: Date, longitude: Double) {
        aerosol = Self.clarity(date: date, longitude: longitude) + 3.2 * w.haze
        let tint = SolarMath.smoothstep(0.15, 0.6, w.haze)
        hazeTint = SIMD3(repeating: 1) + (w.hazeTint - 1) * tint
        isReal = true
        cumulus = Self.setting(for: w.lowCloud, Self.lowCover)
        cumulusHeight = 0.6 + 1.1 * w.convection + 3.4 * w.towering + 0.5 * w.density * w.lowCloud
        cumulusBase = min(max(w.base, 0.5), 2.6)
        density = w.density
        stratus = min(max((w.lowCloud - SolarMath.mix(0.35, 0.85, w.convection)) * 2.5, 0), 1) * (1 - w.towering)
        altocumulus = Self.setting(for: w.midCloud, Self.midCover)
        midSheet = SolarMath.smoothstep(0.40, 0.90, w.midCloud)
        cirrus = Self.setting(for: w.highCloud, Self.highCover)
        let deck = SolarMath.smoothstep(0.55, 0.95, w.lowCloud) * (0.62 + 0.38 * w.density)
        let sheet = SolarMath.smoothstep(0.65, 1, w.midCloud) * 0.6
        overcast = max(deck, sheet, min(w.rain + w.snow, 1) * 0.9)
        pallor = SolarMath.smoothstep(0.55, 0.95, w.lowCloud) * (1 - SolarMath.smoothstep(0.55, 1, w.density)) * (1 - 0.6 * min(w.rain, 1)) * 1.5
        fog = w.fog
        rain = w.rain
        snow = w.snow
        sleet = w.sleet
        lightning = w.lightning
        wind = 0.55 + 0.95 * w.wind
        breeze = w.wind
    }

    /// What to ask of the shader for a reported share of sky: measured from
    /// what it draws, averaged over many skies.
    static let lowCover = [(0.0, 0.45), (0.05, 0.48), (0.12, 0.535), (0.25, 0.595), (0.40, 0.645), (0.55, 0.683), (0.70, 0.709), (0.85, 0.734),
                           (0.95, 0.775), (1.0, 1.0)]
    static let midCover = [(0.0, 0.36), (0.05, 0.402), (0.12, 0.459), (0.25, 0.549), (0.40, 0.628), (0.55, 0.640), (0.70, 0.650), (0.85, 0.697),
                           (0.95, 0.771), (1.0, 0.95)]
    static let highCover = [(0.0, 0.37), (0.05, 0.408), (0.12, 0.459), (0.25, 0.517), (0.40, 0.560), (0.55, 0.607), (0.70, 0.650), (0.85, 0.716),
                            (0.95, 0.790), (1.0, 0.95)]

    private static func setting(for share: Double, _ curve: [(share: Double, setting: Double)]) -> Double {
        guard share >= 0.03, var from = curve.first else { return 0 }
        for to in curve.dropFirst() {
            if share <= to.share { return SolarMath.mix(from.setting, to.setting, (share - from.share) / (to.share - from.share)) }
            from = to
        }
        return from.setting
    }

    /// Some days are crystalline and some milky, so no two sunsets match.
    private static func clarity(date: Date, longitude: Double) -> Double {
        let day = (date.timeIntervalSince1970 / 3600 + longitude / 15) / 24
        return 0.75 + 1.5 * pow(SolarMath.noise(day, seed: 3), 2)
    }

    mutating func ease(toward target: Self, by t: Double) {
        func step(_ path: WritableKeyPath<Self, Double>) { self[keyPath: path] += (target[keyPath: path] - self[keyPath: path]) * t }
        step(\.aerosol); step(\.cumulus); step(\.cumulusHeight); step(\.cumulusBase); step(\.density); step(\.midSheet); step(\.stratus); step(\.altocumulus); step(\.cirrus)
        step(\.overcast); step(\.pallor); step(\.fog); step(\.rain); step(\.snow); step(\.wind)
        step(\.sleet); step(\.lightning); step(\.breeze)
        hazeTint += (target.hazeTint - hazeTint) * t
        isReal = target.isReal
    }
}

nonisolated enum SolarAir {
    /// Share of sunlight that reaches `height` km from an altitude in degrees,
    /// matching the shader's medium. The sun's disc fades across the horizon.
    static func transmittance(altitude: Double, height: Double, aerosol: Double) -> SIMD3<Float> {
        let earth = 6360.0, top = 6460.0
        let r = earth + max(height, 0.02)
        let a = altitude * .pi / 180
        let dip = -acos(min(earth / r, 1))
        // Refraction lifts the disc about half a degree at the horizon.
        let lifted = a + 0.0095 * exp(-max(a, 0) * 14)
        let shadow = SolarMath.smoothstep(-0.0065, 0.0065, lifted - dip)
        guard shadow > 0 else { return .zero }
        let mu = sin(max(lifted, dip + 0.0004))
        let reach = -r * mu + max(0, r * r * (mu * mu - 1) + top * top).squareRoot()
        var depth = SIMD3<Double>.zero
        let steps = 40
        var previous = 0.0
        for i in 0..<steps {
            let end = Double(i + 1) / Double(steps)
            let t1 = reach * end * end, t = (previous + t1) / 2, dt = t1 - previous
            previous = t1
            let h = max((r * r + t * t + 2 * r * mu * t).squareRoot() - earth, 0)
            let ozone = max(0, 1 - abs(h - 25) / 15)
            depth += (SIMD3(5.802e-3, 13.558e-3, 33.1e-3) * exp(-h / 8)
                      + SIMD3(repeating: 4.44e-3 * aerosol * exp(-h / 1.2))
                      + SIMD3(1.250e-3, 1.800e-3, 0.085e-3) * ozone) * dt
        }
        return SIMD3(Float(exp(-depth.x)), Float(exp(-depth.y)), Float(exp(-depth.z))) * Float(shadow)
    }

    /// Eyes adapt as the light goes, but never quite all the way.
    static func exposure(sunAltitude: Double, moonlight: Double) -> Double {
        let stops: [(Double, Double)] = [(-18, 4.5), (-13, 4.7), (-9, 5.1), (-6, 4.85), (-4, 3.95), (-2, 2.8), (0, 1.35),
                                         (2, 0.6), (5, -0.05), (12, -0.6), (30, -0.9), (90, -0.9)]
        var value = stops[0].1
        for (a, b) in zip(stops, stops.dropFirst()) where sunAltitude > a.0 {
            value = SolarMath.mix(a.1, b.1, min((sunAltitude - a.0) / (b.0 - a.0), 1))
        }
        return exp2(value - 0.6 * moonlight * SolarMath.smoothstep(-6, -14, sunAltitude))
    }
}
