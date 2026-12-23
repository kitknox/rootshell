// SolarWeather.swift
// rootshell

import Foundation

/// Local conditions for the Solar scene, supplied by the host. Shares run 0...1.
public nonisolated struct SolarWeather: Equatable, Sendable {
    public var lowCloud: Double
    public var midCloud: Double
    public var highCloud: Double
    /// Height of the low cloud's base, km.
    public var base: Double
    /// Optical thickness of the low cloud.
    public var density: Double
    /// 0 for stable sheets, 1 for heaps.
    public var convection: Double
    /// Growth into storm towers.
    public var towering: Double
    public var rain: Double
    public var snow: Double
    /// Share of it that falls as pellets.
    public var sleet: Double
    public var fog: Double
    public var haze: Double
    public var hazeTint: SIMD3<Double>
    /// 1 is about 15 m/s.
    public var wind: Double
    /// How stormy it is; the source's `lightning` takes it as a rate.
    public var lightning: Double

    public init(lowCloud: Double, midCloud: Double, highCloud: Double, base: Double, density: Double, convection: Double, towering: Double,
                rain: Double, snow: Double, sleet: Double, fog: Double, haze: Double, hazeTint: SIMD3<Double>, wind: Double,
                lightning: Double) {
        self.lowCloud = lowCloud
        self.midCloud = midCloud
        self.highCloud = highCloud
        self.base = base
        self.density = density
        self.convection = convection
        self.towering = towering
        self.rain = rain
        self.snow = snow
        self.sleet = sleet
        self.fog = fog
        self.haze = haze
        self.hazeTint = hazeTint
        self.wind = wind
        self.lightning = lightning
    }
}

/// Lightning as it looks at one moment.
public nonisolated struct SolarFlash: Equatable, Sendable {
    public var seed: UInt64
    /// Where it leaves the cloud, uv of the scene.
    public var origin: SIMD2<Float>
    /// 0...1.
    public var brightness: Double
    /// Whether the channel shows, or only the cloud lights up.
    public var showsBolt: Bool

    public init(seed: UInt64, origin: SIMD2<Float>, brightness: Double, showsBolt: Bool) {
        self.seed = seed
        self.origin = origin
        self.brightness = brightness
        self.showsBolt = showsBolt
    }
}

/// One piece of a bolt, mirrored by BoltSegment in WeatherShared.h.
public nonisolated struct SolarBoltSegment: Sendable {
    var ends: SIMD4<Float>   // start xy, end xy in uv
    var style: SIMD4<Float>  // width in pixels, brightness, reserved, reserved

    public init(ends: SIMD4<Float>, style: SIMD4<Float>) {
        self.ends = ends
        self.style = style
    }
}

/// One forecast, read by the renderer as time passes without asking the host again.
public nonisolated struct SolarWeatherSource: Equatable, Sendable {
    let id: String
    let conditions: @Sendable (Date) -> SolarWeather
    let lightning: @Sendable (_ at: Date, _ rate: Double) -> SolarFlash?
    let bolt: @Sendable (_ flash: SolarFlash, _ bottom: Float) -> [SolarBoltSegment]

    /// `id` changes whenever `conditions` would answer differently.
    public init(id: String, conditions: @escaping @Sendable (Date) -> SolarWeather,
                lightning: @escaping @Sendable (_ at: Date, _ rate: Double) -> SolarFlash?,
                bolt: @escaping @Sendable (_ flash: SolarFlash, _ bottom: Float) -> [SolarBoltSegment]) {
        self.id = id
        self.conditions = conditions
        self.lightning = lightning
        self.bolt = bolt
    }

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}
