// SolarWeatherBridge.swift
// rootshell

#if !CHINA_BUILD
import Foundation
import RootshellEffects

/// Lends Live Weather's data to the Solar effect: the same store, provider,
/// and reading of the forecast.
@MainActor
enum SolarWeatherBridge {
    static func install() {
        EffectEnvironment.configureSolarWeather(source: source, follow: follow)
    }

    private static func source(in city: WeatherCity?) -> SolarWeatherSource? {
        guard let snapshot = WeatherStore.shared.snapshot(for: WeatherLocationSelection(city)) else { return nil }
        let observed = snapshot.observation?.date.timeIntervalSince1970 ?? 0
        return SolarWeatherSource(id: "\(snapshot.fetchedAt.timeIntervalSince1970) \(observed) \(snapshot.nowcast != nil)") { date in
            SolarWeather(WeatherTimeline.target(at: date, snapshot: snapshot))
        } lightning: { date, rate in
            let time = date.timeIntervalSinceReferenceDate
            return LightningSchedule.activeStrike(at: time, rate: rate).map {
                SolarFlash(seed: $0.seed, origin: SIMD2($0.position, $0.top), brightness: LightningSchedule.flash(at: time, strike: $0),
                           showsBolt: $0.showsBolt)
            }
        } bolt: { flash, bottom in
            var segments: [LightningSegment] = []
            LightningSchedule.buildBolt(seed: flash.seed, top: flash.origin, bottomY: bottom, into: &segments)
            return segments.map { SolarBoltSegment(ends: $0.ends, style: $0.style) }
        }
    }

    private static func follow(_ city: WeatherCity?) async {
        let live = EffectManager.shared.effect(withId: "liveWeather")?.asEffect(LiveWeatherEffect.self)
        await WeatherStore.shared.hold(WeatherLocationSelection(city), provider: live?.configuration.providerChoice ?? WeatherProviderChoice(),
                                       quiet: true)
    }
}

nonisolated extension SolarWeather {
    init(_ state: WeatherVisualState) {
        self.init(lowCloud: state.cloudLow, midCloud: state.cloudMid, highCloud: state.cloudHigh, base: state.cloudBase,
                  density: state.cloudDensity, convection: state.cumuliform, towering: state.towering, rain: state.rain, snow: state.snow, sleet: state.sleetMix,
                  fog: state.fog, haze: state.haze, hazeTint: state.hazeTint, wind: state.windStrength, lightning: state.lightning)
    }
}
#endif
