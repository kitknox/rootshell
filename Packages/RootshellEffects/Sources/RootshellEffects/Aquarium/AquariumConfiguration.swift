// AquariumConfiguration.swift
// rootshell

import CoreFoundation
import Foundation
import simd

public nonisolated struct AquariumConfiguration: Equatable, Sendable {
    public init(fishCount: Int = 8) { self.fishCount = fishCount }

    public enum Lighting: String, CaseIterable, Sendable {
        case theme, tropical, moonlight, amber, custom
    }

    public enum Quality: String, CaseIterable, Sendable {
        case economical, balanced, cinematic
        var pixelBudget: Double {
            switch self {
            case .economical: return 700_000
            case .balanced: return 1_400_000
            case .cinematic: return 2_800_000
            }
        }
        var shadowSize: Int {
            switch self {
            case .economical: return 512
            case .balanced: return 1024
            case .cinematic: return 1536
            }
        }
        var framesPerSecond: Int { self == .cinematic ? 60 : 30 }
        /// Passes averaged into the still reef, and how many join each frame.
        var reefSamples: Int {
            switch self {
            case .economical: return 48
            case .balanced: return 64
            case .cinematic: return 96
            }
        }
        var reefSamplesPerFrame: Int { 1 }
    }

    public var intensity: Double = 0.30
    public var speed: Double = 1.0
    public var fishCount: Int
    public var kelpDensity: Double = 0.75
    public var currentStrength: Double = 0.45
    public var lighting: Lighting = .theme
    public var lightColor: String = "#91E7ED"
    public var lightIntensity: Double = 1.1
    public var lightAngle: Double = -0.35
    public var warmth: Double = 0.0
    public var exposure: Double = 0.0
    public var saturation: Double = 1.0
    public var caustics: Double = 0.65
    public var haze: Double = 0.45
    public var bloom: Double = 0.25
    public var readingProtection: Double = 0.45
    public var bubbles: Bool = true
    public var particles: Bool = true
    public var paused: Bool = false
    public var quality: Quality = .balanced

    static func finite(_ value: Double, _ range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
    }

    public func sanitized() -> Self {
        var c = self
        c.intensity = Self.finite(c.intensity, 0...1, fallback: 0.30)
        c.speed = Self.finite(c.speed, 0...2, fallback: 1)
        c.fishCount = min(max(c.fishCount, 0), 64)
        c.kelpDensity = Self.finite(c.kelpDensity, 0...1, fallback: 0.75)
        c.currentStrength = Self.finite(c.currentStrength, 0...1, fallback: 0.45)
        c.lightColor = AquariumRGB(hex: c.lightColor)?.hex ?? "#91E7ED"
        c.lightIntensity = Self.finite(c.lightIntensity, 0...3, fallback: 1.1)
        c.lightAngle = Self.finite(c.lightAngle, -1...1, fallback: -0.35)
        c.warmth = Self.finite(c.warmth, -1...1, fallback: 0)
        c.exposure = Self.finite(c.exposure, -2...2, fallback: 0)
        c.saturation = Self.finite(c.saturation, 0...1.5, fallback: 1)
        c.caustics = Self.finite(c.caustics, 0...1, fallback: 0.65)
        c.haze = Self.finite(c.haze, 0...1, fallback: 0.45)
        c.bloom = Self.finite(c.bloom, 0...1, fallback: 0.25)
        c.readingProtection = Self.finite(c.readingProtection, 0...1, fallback: 0.45)
        return c
    }

    public var dictionary: [String: Any] {
        let c = sanitized()
        return [
            "version": 1, "intensity": c.intensity, "speed": c.speed,
            "fishCount": c.fishCount, "kelpDensity": c.kelpDensity,
            "currentStrength": c.currentStrength, "lighting": c.lighting.rawValue,
            "lightColor": c.lightColor, "lightIntensity": c.lightIntensity,
            "lightAngle": c.lightAngle, "warmth": c.warmth,
            "exposure": c.exposure, "saturation": c.saturation,
            "caustics": c.caustics, "haze": c.haze, "bloom": c.bloom,
            "readingProtection": c.readingProtection, "bubbles": c.bubbles,
            "particles": c.particles, "paused": c.paused, "quality": c.quality.rawValue
        ]
    }

    /// Partial/older dictionaries retain defaults. Unknown future keys are ignored.
    public static func decode(_ data: [String: Any], defaults: Self = Self()) -> Self {
        var c = defaults
        func number(_ key: String, _ fallback: Double) -> Double {
            // Native dictionaries contain Int; JSONSerialization produces NSNumber.
            // CFBoolean also bridges to NSNumber, but is not a valid numeric setting.
            guard let value = data[key] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID() else { return fallback }
            return value.doubleValue
        }
        c.intensity = number("intensity", c.intensity)
        c.speed = number("speed", c.speed)
        // Clamp before integer conversion: JSON numbers may be huge or nonfinite.
        c.fishCount = Int(finite(number("fishCount", Double(c.fishCount)), 0...64, fallback: Double(c.fishCount)))
        c.kelpDensity = number("kelpDensity", c.kelpDensity)
        c.currentStrength = number("currentStrength", c.currentStrength)
        c.lightIntensity = number("lightIntensity", c.lightIntensity)
        c.lightAngle = number("lightAngle", c.lightAngle)
        c.warmth = number("warmth", c.warmth)
        c.exposure = number("exposure", c.exposure)
        c.saturation = number("saturation", c.saturation)
        c.caustics = number("caustics", c.caustics)
        c.haze = number("haze", c.haze)
        c.bloom = number("bloom", c.bloom)
        c.readingProtection = number("readingProtection", c.readingProtection)
        c.lightColor = data["lightColor"] as? String ?? c.lightColor
        c.bubbles = data["bubbles"] as? Bool ?? c.bubbles
        c.particles = data["particles"] as? Bool ?? c.particles
        c.paused = data["paused"] as? Bool ?? c.paused
        if let raw = data["lighting"] as? String, let mode = Lighting(rawValue: raw) { c.lighting = mode }
        if let raw = data["quality"] as? String, let quality = Quality(rawValue: raw) { c.quality = quality }
        return c.sanitized()
    }
}

public nonisolated struct AquariumRGB: Equatable, Sendable {
    public var r: Float
    public var g: Float
    public var b: Float
    public init(_ r: Float, _ g: Float, _ b: Float) { self.r = r; self.g = g; self.b = b }
    public init?(hex: String) {
        let text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard digits.utf8.count == 6,
              digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let bits = UInt32(digits, radix: 16) else { return nil }
        self.init(Float((bits >> 16) & 255) / 255, Float((bits >> 8) & 255) / 255, Float(bits & 255) / 255)
    }
    public var hex: String {
        func byte(_ f: Float) -> Int { Int((min(max(f.isFinite ? f : 0, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
    var luminance: Float { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    var linear: SIMD3<Float> {
        func channel(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return SIMD3(channel(r), channel(g), channel(b))
    }
}

nonisolated struct AquariumPalette: Equatable, Sendable {
    var water: SIMD3<Float>
    var light: SIMD3<Float>
    var fill: SIMD3<Float>
    var isLight: Bool

    static func make(configuration: AquariumConfiguration, background: String, palette: [String]) -> Self {
        let c = configuration.sanitized()
        let bg = AquariumRGB(hex: background) ?? AquariumRGB(0.07, 0.09, 0.14)
        // Linear light throughout. Reef water scatters blue-green and sunlight
        // through it stays close to white, which is what keeps the corals' color.
        let reef = SIMD3<Float>(0.010, 0.100, 0.190), sun = SIMD3<Float>(1.0, 0.95, 0.84)
        /// `color`'s hue at the brightness of `other`.
        func matched(_ color: SIMD3<Float>, to other: SIMD3<Float>) -> SIMD3<Float> {
            color * (simd_dot(other, Self.luma) / max(simd_dot(color, Self.luma), 0.001))
        }
        var water = reef, key = sun
        switch c.lighting {
        case .theme:
            let blue = palette.count > 4 ? AquariumRGB(hex: palette[4])?.linear : nil
            let cyan = palette.count > 6 ? AquariumRGB(hex: palette[6])?.linear : nil
            // A pale theme blue would turn the water to milk; deepen it first.
            let deep = blue.map { simd_max($0 - simd_reduce_min($0) * 0.8, SIMD3(repeating: 0.004)) } ?? reef
            water = simd_mix(reef, simd_min(matched(deep, to: reef), SIMD3(repeating: 0.34)), SIMD3(repeating: 0.55))
            water = simd_mix(water, matched(bg.linear + 0.002, to: reef), SIMD3(repeating: 0.10))
            key = simd_mix(sun, matched(cyan ?? sun, to: sun), SIMD3(repeating: 0.22))
        case .tropical:
            water = SIMD3(0.006, 0.135, 0.205); key = SIMD3(1.0, 0.97, 0.86)
        case .moonlight:
            water = SIMD3(0.008, 0.026, 0.105); key = SIMD3(0.34, 0.50, 0.86)
        case .amber:
            water = SIMD3(0.040, 0.080, 0.072); key = SIMD3(1.0, 0.70, 0.36)
        case .custom:
            let light = (AquariumRGB(hex: c.lightColor) ?? AquariumRGB(0.57, 0.91, 0.93)).linear
            key = matched(light + 0.02, to: sun)
            water = simd_mix(reef, matched(light + 0.02, to: reef), SIMD3(repeating: 0.45))
        }
        let temperature = c.warmth < 0 ? SIMD3<Float>(0.42, 0.68, 1.15) : SIMD3<Float>(1.12, 0.70, 0.36)
        key = simd_mix(key, key * temperature, SIMD3(repeating: Float(abs(c.warmth)) * 0.8))
        return Self(water: water, light: key, fill: water * 0.85 + key * 0.035, isLight: bg.luminance > 0.5)
    }
    private static let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    /// The same palette in a place's own water and light.
    func adapted(to mood: AquariumDestination.Mood) -> Self {
        var palette = self
        // Water that is not blue to begin with keeps its own hue.
        let blue = aqSmooth(0.95, 1.4, water.z / max(water.y, 0.001))
        palette.water *= simd_mix(.one, mood.water, SIMD3(repeating: blue))
        palette.light *= mood.tint
        palette.fill = palette.water * 0.85 + palette.light * 0.035
        return palette
    }
}
