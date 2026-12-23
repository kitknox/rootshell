// Precipitation.swift
// rootshell

/// How much is falling and what colour it is, for every effect that shows
/// weather. WeatherShared.h places and shapes the drops.
public nonisolated enum Precipitation {
    /// One instanced draw.
    public nonisolated struct Batch: Equatable, Sendable {
        /// 0 rain, 1 snow, 2 pellets.
        public let kind: Float
        public let count: Float
        public var instances: Int { Int(count.rounded(.up)) }
        public var isSnow: Bool { kind == 1 }
    }

    /// `rain`, `snow`, and `sleetMix`, the share that falls as pellets, run 0...1.
    public static func batches(rain: Double, snow: Double, sleetMix: Double, maxDrops: Int, maxFlakes: Int) -> [Batch] {
        guard rain > 0.01 || snow > 0.01 else { return [] }
        let drops = Float(maxDrops), flakes = Float(maxFlakes)
        return [Batch(kind: 0, count: drops * Float(min(rain * 1.15, 1) * (1 - sleetMix * 0.5))),
                Batch(kind: 2, count: drops * Float(0.4 * max(rain, snow) * sleetMix)),
                Batch(kind: 1, count: flakes * Float(min(snow * 1.1, 1)))].filter { $0.count >= 0.5 }
    }

    /// Display colour. `daylight` and a lightning `flash` run 0...1.
    public static func color(snow: Bool, isLight: Bool, daylight: Float, flash: Float) -> SIMD3<Float> {
        switch (snow, isLight) {
        case (false, true): SIMD3(0.16, 0.20, 0.28)
        case (false, false): SIMD3(0.70, 0.76, 0.86) * (0.7 + 0.3 * daylight + 0.6 * flash)
        case (true, true): SIMD3(0.40, 0.46, 0.56)
        case (true, false): SIMD3(0.92, 0.94, 0.98) * (0.75 + 0.25 * daylight + 0.4 * flash)
        }
    }
}
