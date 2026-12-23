import Foundation
import Testing
@testable import RootshellEffects

@MainActor
struct SolarSceneTests {
    private let stage = SolarStage(width: 1206, height: 2622, pointScale: 3)

    @Test func settingsRoundTrip() {
        let effect = SolarGraphEffect()
        #expect(!effect.reserveOceanSpace)
        effect.decodeConfiguration(["oceanWaveAmplitude": 0.7, "showWhaleAnimation": false, "manualTimezoneId": "Asia/Tokyo",
                                    "reserveOceanSpace": true])
        let restored = SolarGraphEffect()
        restored.decodeConfiguration(effect.encodeConfiguration())
        #expect(restored.oceanWaveAmplitude == 0.7)
        #expect(!restored.showWhaleAnimation)
        #expect(restored.reserveOceanSpace)
        #expect(restored.manualTimezone.identifier == "Asia/Tokyo")
    }

    @Test func locationSourceRoundTrips() {
        let oslo = WeatherCity(name: "Oslo", latitude: 59.9, longitude: 10.7)
        let effect = SolarGraphEffect()
        #expect(effect.locationSource == .device)
        effect.locationSource = .city
        effect.city = oslo
        let restored = SolarGraphEffect()
        restored.decodeConfiguration(effect.encodeConfiguration())
        #expect(restored.activeCity == oslo)
        #expect(restored.getBestLocation().latitude == 59.9)
        // The choice outlives a spell on another source.
        restored.locationSource = .timeZone
        #expect(restored.activeCity == nil && restored.city == oslo)
        #expect(restored.getBestLocation().latitude != 59.9)
        // Settings from before cities.
        let older = SolarGraphEffect()
        older.decodeConfiguration(["useLocation": false])
        #expect(older.locationSource == .timeZone)
    }

    @Test func fallingWeatherFollowsItsStrength() {
        func counts(_ rain: Double, _ snow: Double, _ sleet: Double) -> [Float: Float] {
            Dictionary(uniqueKeysWithValues: Precipitation.batches(rain: rain, snow: snow, sleetMix: sleet, maxDrops: 1_000, maxFlakes: 500)
                .map { ($0.kind, $0.count) })
        }
        #expect(counts(0, 0, 0).isEmpty)
        #expect(counts(0.5, 0, 0).keys.sorted() == [0])
        #expect(counts(0, 0.5, 0).keys.sorted() == [1])
        #expect(counts(0.35, 0.3, 0.5).keys.sorted() == [0, 1, 2])
        #expect(counts(0.8, 0, 0)[0]! > counts(0.2, 0, 0)[0]!)
    }

    @Test func citiesOffTheMapAreIgnored() {
        #expect(WeatherCity(configuration: ["cityName": "Nowhere", "cityLatitude": 95, "cityLongitude": 0]) == nil)
        #expect(WeatherCity(configuration: ["cityName": "Quito", "cityLatitude": 0, "cityLongitude": -78])?.longitude == -78)
    }

    // MARK: Dial

    @Test(arguments: [-33.9, 0.0, 37.8, 59.9])
    func sunRisesLeftPeaksAndSetsRight(latitude: Double) {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        var last: Double?
        for minute in stride(from: 0, to: 1440, by: 5) {
            let date = start.addingTimeInterval(Double(minute) * 60)
            let sun = SolarCalculator.calculatePosition(date: date, latitude: latitude, longitude: 10)
            let dial = SolarDial(altitude: sun.altitude, azimuth: sun.azimuth, latitude: latitude)
            let at = stage.position(on: dial, altitude: sun.altitude)
            // Above the horizon on screen exactly when it is in the sky.
            if abs(sun.altitude) > 1 { #expect((at.y < stage.horizon) == (sun.altitude > 0)) }
            // Always onward, except where night wraps from one end to the other.
            if let last, dial.progress > last - 1 { #expect(dial.progress >= last - 0.02) }
            last = dial.progress
        }
    }

    @Test func polarNightKeepsTheSunDown() {
        let midwinter = Date(timeIntervalSince1970: 1_797_854_400) // 2026-12-21 12:00 UTC
        for hour in 0..<24 {
            let date = midwinter.addingTimeInterval(Double(hour) * 3600)
            let sun = SolarCalculator.calculatePosition(date: date, latitude: 78, longitude: 15)
            let dial = SolarDial(altitude: sun.altitude, azimuth: sun.azimuth, latitude: 78)
            #expect(stage.position(on: dial, altitude: sun.altitude).y > stage.horizon)
        }
    }

    @Test func sunlightReddensAndFades() {
        let high = SolarAir.transmittance(altitude: 60, height: 0.02, aerosol: 1)
        let low = SolarAir.transmittance(altitude: 2, height: 0.02, aerosol: 1)
        #expect(low.x / low.z > 4 * high.x / high.z)
        #expect(SolarAir.transmittance(altitude: -3, height: 0.02, aerosol: 1) == .zero)
        // High cloud still catches the sun after it has set at sea level.
        #expect(SolarAir.transmittance(altitude: -2, height: 9, aerosol: 1).x > 0)
    }

    @Test func demoRunsFromItsStart() {
        var input = SolarSceneInput()
        input.demoStart = Date(timeIntervalSince1970: 1_000)
        input.speed = 60
        #expect(input.date(at: Date(timeIntervalSince1970: 1_010)) == Date(timeIntervalSince1970: 1_600))
        input.speed = 1
        #expect(input.date(at: Date(timeIntervalSince1970: 1_010)) == Date(timeIntervalSince1970: 1_010))
    }

    // MARK: Weather

    private func weather(low: Double = 0, density: Double = 0.4, rain: Double = 0, sleet: Double = 0, fog: Double = 0,
                         wind: Double = 0.2, lightning: Double = 0) -> SolarWeather {
        SolarWeather(lowCloud: low, midCloud: 0, highCloud: 0, base: 1, density: density, convection: 0.5, towering: 0, rain: rain, snow: 0,
                     sleet: sleet, fog: fog, haze: 0, hazeTint: SIMD3(1, 1, 1), wind: wind, lightning: lightning)
    }

    @Test func skyFollowsTheWeather() {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        func mood(_ w: SolarWeather) -> SolarMood { SolarMood(weather: w, date: date, longitude: 0) }
        let clear = mood(weather()), deck = mood(weather(low: 1, density: 0.8, rain: 0.5, sleet: 0.4, wind: 0.8, lightning: 0.6))
        #expect(clear.cumulus == 0 && clear.cirrus == 0 && clear.overcast == 0)
        #expect(deck.overcast > 0.8 && deck.stratus > 0.9 && deck.rain == 0.5)
        #expect(deck.wind > clear.wind && deck.breeze > clear.breeze)
        #expect(deck.sleet == 0.4 && deck.lightning == 0.6)
        var eased = clear
        eased.ease(toward: deck, by: 0.5)
        #expect(eased.overcast > 0 && eased.overcast < deck.overcast)
        eased.ease(toward: deck, by: 1)
        #expect(abs(eased.overcast - deck.overcast) < 1e-9 && abs(eased.wind - deck.wind) < 1e-9)
        #expect(abs(eased.sleet - 0.4) < 1e-9 && abs(eased.lightning - 0.6) < 1e-9 && abs(eased.breeze - deck.breeze) < 1e-9)
    }

    @Test func reportedCoverSetsTheClouds() {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        var last = SolarMood(weather: weather(), date: date, longitude: 0)
        #expect(last.isReal && last.cumulus == 0 && last.altocumulus == 0 && last.cirrus == 0)
        // More cloud outside is always more cloud here, up to a closed sky.
        for step in 1...20 {
            var w = weather(low: Double(step) / 20)
            w.midCloud = w.lowCloud
            w.highCloud = w.lowCloud
            let next = SolarMood(weather: w, date: date, longitude: 0)
            #expect(next.cumulus > last.cumulus && next.altocumulus > last.altocumulus && next.cirrus > last.cirrus)
            last = next
        }
        #expect(last.cumulus == 1 && last.midSheet == 1)
        #expect(!SolarMood(date: date, longitude: 0, night: 0).isReal)
        // Thin, dry cloud is pale; storm cloud isn't.
        func pallor(_ density: Double, rain: Double) -> Double {
            SolarMood(weather: weather(low: 1, density: density, rain: rain), date: date, longitude: 0).pallor
        }
        #expect(pallor(0.6, rain: 0) > pallor(0.78, rain: 0.4))
        #expect(pallor(1, rain: 0.8) == 0)
    }

    @Test func weatherSourcesCompareByForecast() {
        let sky = weather()
        func source(_ id: String) -> SolarWeatherSource {
            SolarWeatherSource(id: id, conditions: { _ in sky }, lightning: { _, _ in nil }, bolt: { _, _ in [] })
        }
        #expect(source("a") == source("a"))
        #expect(source("a") != source("b"))
    }

    // MARK: Wildlife

    @Test(arguments: SeabirdSpecies.allCases, SolarFlock.Course.allCases)
    func flocksCrossAndLeave(species: SeabirdSpecies, course: SolarFlock.Course) {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<12 {
            let flock = SolarFlock(species: species, course: course, stage: stage, now: 0, using: &random)
            #expect(flock.duration > 3 && flock.duration < 120)
            var seen = false
            for t in stride(from: 0, to: flock.duration, by: 0.5) {
                var birds: [SolarBirdInstance] = []
                flock.append(to: &birds, now: t)
                for bird in birds {
                    let p = bird.origin
                    #expect(p.x.isFinite && p.y.isFinite && p.z.isFinite)
                    // Never under the water.
                    #expect(p.w > 0)
                    let x = Double(p.x / p.z) * stage.focal + stage.width / 2
                    if x > 0, x < stage.width { seen = true }
                }
            }
            #expect(seen)
        }
    }

    @Test func wingsStayInOnePiece() {
        for species in SeabirdSpecies.allCases {
            let length = SolarBirdMeshes.shoulder(species).y
            for beat in stride(from: 0.0, to: 2 * .pi, by: 0.3) {
                let stations = SolarWingPose(species: species, beat: beat, power: 1).stations(species)
                #expect(stations.count == SolarBirdMeshes.stations)
                for (a, b) in zip(stations, stations.dropFirst()) {
                    let step = SIMD3(b.x - a.x, b.y - a.y, b.w - a.w).length
                    #expect(abs(step - length / Float(stations.count - 1)) < length * 0.03)
                }
            }
        }
    }

    @Test(arguments: [SolarWhale.Visit.breathing, .breach])
    func whaleKeepsItsLength(visit: SolarWhale.Visit) {
        var random = SystemRandomNumberGenerator()
        let whale = SolarWhale(visit: visit, stage: stage, now: 0, using: &random)
        var surfaced = false
        for t in stride(from: 0.0, to: whale.duration, by: 0.25) {
            let pose = whale.pose(now: t)
            #expect(pose.count == SolarWhaleMesh.stations)
            var length: Float = 0
            for (a, b) in zip(pose, pose.dropFirst()) { length += SIMD3(b.x - a.x, b.y - a.y, 0).length }
            #expect(abs(length - SolarWhaleMesh.length) < 1.2)
            if pose.contains(where: { $0.y > 0.2 }) { surfaced = true }
        }
        #expect(surfaced)
        #expect(!whale.bursts.isEmpty)
        #expect(whale.pose(now: 0).allSatisfy { $0.y < -1 })
        #expect(whale.pose(now: whale.duration).allSatisfy { $0.y < -1 })
    }

    @Test func visitsAreRareAndRespectSettings() {
        func visits(_ change: (inout SolarSceneInput) -> Void, sunAltitude: Double, seconds: Double = 1_800, flyable: Bool = true) -> (birds: Bool, whale: Bool) {
            var input = SolarSceneInput()
            change(&input)
            var life = SolarWildlife()
            var result = (birds: false, whale: false)
            for t in stride(from: 0, to: seconds, by: 0.5) {
                life.advance(input: input, now: t, sunAltitude: sunAltitude, flyable: flyable, stage: stage)
                if !life.flocks.isEmpty { result.birds = true }
                if life.whale != nil { result.whale = true }
            }
            return result
        }
        #expect(visits({ _ in }, sunAltitude: 30) == (true, true))
        #expect(visits({ _ in }, sunAltitude: 30, seconds: 100) == (false, false))
        #expect(visits({ _ in }, sunAltitude: -20) == (false, true))
        #expect(visits({ $0.showBirds = false; $0.showWhale = false }, sunAltitude: 30) == (false, false))
        #expect(visits({ $0.showOcean = false }, sunAltitude: 30) == (true, false))
        #expect(visits({ $0.reduceMotion = true }, sunAltitude: 30) == (false, false))
        #expect(visits({ _ in }, sunAltitude: 30, flyable: false) == (false, true))
    }

    // MARK: GPU data

    @Test func meshesIndexTheirOwnVertices() {
        let birds = SolarBirdMeshes()
        #expect(birds.vertices.count < Int(UInt16.max))
        #expect(birds.indices.allSatisfy { Int($0) < birds.vertices.count })
        #expect(birds.ranges.count == SeabirdSpecies.allCases.count)
        #expect(birds.vertices.allSatisfy { $0.position.x.isFinite && $0.normal.y.isFinite })
        let whale = SolarWhaleMesh()
        #expect(whale.vertices.count < Int(UInt16.max))
        #expect(whale.indices.allSatisfy { Int($0) < whale.vertices.count })
        #expect(whale.vertices.allSatisfy { $0.place.z.isFinite && $0.normal.y.isFinite })
    }

    @Test func recordsMatchTheShaders() {
        #expect(MemoryLayout<SolarUniforms>.stride == 37 * 16)
        #expect(MemoryLayout<SolarFall>.stride == 2 * 16)
        #expect(MemoryLayout<SolarBoltSegment>.stride == 2 * 16)
        #expect(MemoryLayout<SolarWaveParams>.stride == 3 * 16)
        #expect(MemoryLayout<SolarStar>.stride == 2 * 16)
        #expect(MemoryLayout<SolarBirdVertex>.stride == 3 * 16)
        #expect(MemoryLayout<SolarBirdInstance>.stride == 15 * 16)
        #expect(MemoryLayout<SolarWhaleVertex>.stride == 3 * 16)
        #expect(MemoryLayout<SolarSprayRecord>.stride == 3 * 16)
    }
}
