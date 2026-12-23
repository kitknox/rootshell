// SolarScene.swift
// rootshell
// The Solar effect's renderer, with no view code. Slow things are painted
// rarely and read back: the air a few times a minute, clouds a tile at a time,
// the night maps once. Only the water, and whatever is flying, is new each frame.

import Foundation
import Metal

/// How often each part of the scene needs drawing.
nonisolated struct SolarDemand: Equatable, Sendable {
    /// Frames a second for the sky, which covers most of the screen.
    var sky: Double
    /// Frames a second for the strip of water.
    var sea: Double
    /// Frames a second for rain or snow, on a layer of its own.
    var fall = 0.0
}

nonisolated final class SolarScene {
    private nonisolated enum Failure: Error { case unavailable(String) }

    let context: SolarGPUContext
    private(set) var uniforms = SolarUniforms()
    private(set) var stage = SolarStage(width: 1, height: 1, pointScale: 1)
    private(set) var demand = SolarDemand(sky: 8, sea: 30)
    private(set) var life = SolarWildlife()

    // Air
    private let transmittance: MTLTexture
    private let multiple: MTLTexture
    private let sunGas: MTLTexture
    private let sunHaze: MTLTexture
    private let moonGas: MTLTexture
    private let moonHaze: MTLTexture
    private var tabulatedAerosol = -1.0
    private var tabulatedSun = Double.nan
    private var tabulatedMoon = Double.nan

    // Screen-sized pictures
    private var backdropSky: MTLTexture?
    private var backdropHaze: MTLTexture?
    private var mirror: MTLTexture?
    private var backdropStage: SolarStage?
    private var lastBackdrop = -Double.infinity

    // Clouds: two finished keyframes and one being painted
    private struct Keyframe {
        var texture: MTLTexture
        var time = 0.0
        var stage: SolarStage
    }
    private struct Painting {
        var key: Keyframe
        var uniforms: SolarUniforms
        var tile = 0
    }
    private var cloudA: Keyframe?
    private var cloudB: Keyframe?
    private var painting: Painting?
    private var spareClouds: [MTLTexture] = []
    private var cloudTime: Double
    private var cloudInterval = 20.0
    /// The second keyframe's way in: how much of it showed at the start, and cloud times.
    private var blend = (from: 0.0, start: 0.0, end: 0.0)
    /// The real weather has only just arrived, and the clouds up there are made up.
    private var outdated = false
    private var replacing = false
    private var settledAt = -Double.infinity
    private var stageSettledAt = -Double.infinity
    /// When the first clouds were ready; they fade in from there.
    private var cloudsSince: Double?
    private static let cloudTiles = 24
    private static let cloudFade = 1.6
    private static let cloudBase = 1.25
    /// Kilometres a second at the cumulus base; higher layers keep its angular rate.
    private static let cloudWind = SIMD2(0.0046, -0.0014)

    // Water
    private let spectrum: MTLBuffer
    private let waveWork: MTLBuffer
    private let foam: MTLBuffer
    private let displacement: MTLTexture
    private let slope: MTLTexture
    /// One view per mip level, displacement and slope.
    private let displacementLevels: [MTLTexture]
    private let slopeLevels: [MTLTexture]
    private var waveParams = SolarWaveParams(cascades: .zero, wind: .zero, step: .zero)
    private var spectrumWind = SIMD4<Float>.zero
    private var waterTime = 0.0
    private var waterStep = 0.0
    private static let patches = SIMD4<Float>(389, 67.3, 11.9, 2.17)

    // Wildlife
    private var birdBuffers: [MTLBuffer] = []
    private var birdBuffer: MTLBuffer?
    private var birdDraws: [(species: SeabirdSpecies, first: Int, count: Int, low: Bool)] = []
    private static let birdCapacity = 48

    /// True while the scene slides after the keyboard, uncovering the water below it.
    var isReframing = false

    private var input = SolarSceneInput()
    private var lastNow: Double?
    private var lastDate: Date?
    private var lastPlace: SIMD2<Double>?
    private var mood: SolarMood?
    private var weatherSource: SolarWeatherSource?
    private var weatherRead = Date.distantPast
    private var conditions: SolarWeather?
    private var skyTime = 0.0
    private var frame: Float = 0
    private var moonShown = false
    private var starsShown = false
    private var cloudy = false
    private var meteors = SolarMeteors()
    private var fall: [Precipitation.Batch] = []
    private var flash: SolarFlash?
    private var bolt: [SolarBoltSegment] = []
    private var boltSeed: UInt64?

    init(context: SolarGPUContext, seed: Double = Date().timeIntervalSince1970) throws {
        self.context = context
        let device = context.device
        func table(_ width: Int, _ height: Int, _ label: String) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { throw Failure.unavailable(label) }
            t.label = label
            return t
        }
        transmittance = try table(256, 64, "Solar transmittance")
        multiple = try table(32, 32, "Solar multiple scattering")
        sunGas = try table(128, 128, "Solar sun sky")
        sunHaze = try table(128, 128, "Solar sun haze")
        moonGas = try table(128, 128, "Solar moon sky")
        moonHaze = try table(128, 128, "Solar moon haze")
        func waves(_ label: String) throws -> MTLTexture {
            let d = MTLTextureDescriptor()
            d.textureType = .type2DArray
            d.pixelFormat = .rgba16Float
            d.width = 128; d.height = 128; d.arrayLength = 4
            d.mipmapLevelCount = 8
            d.usage = [.shaderRead, .shaderWrite, .pixelFormatView]
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { throw Failure.unavailable(label) }
            t.label = label
            return t
        }
        displacement = try waves("Solar wave displacement")
        slope = try waves("Solar wave slope")
        func levels(_ texture: MTLTexture) throws -> [MTLTexture] {
            try (0..<texture.mipmapLevelCount).map { level in
                guard let view = texture.makeTextureView(pixelFormat: texture.pixelFormat, textureType: .type2DArray,
                                                         levels: level..<level + 1, slices: 0..<4) else { throw Failure.unavailable("Wave mip") }
                return view
            }
        }
        displacementLevels = try levels(displacement)
        slopeLevels = try levels(slope)
        let cells = 4 * 128 * 128
        guard let spectrum = device.makeBuffer(length: cells * 16, options: .storageModePrivate),
              let work = device.makeBuffer(length: cells * 2 * 8, options: .storageModePrivate),
              let foam = device.makeBuffer(length: cells * 4, options: .storageModePrivate) else {
            throw Failure.unavailable("Wave buffers")
        }
        self.spectrum = spectrum
        waveWork = work
        self.foam = foam
        cloudTime = SolarMath.hash((seed / 86_400).rounded(.down)) * 40_000 + seed.truncatingRemainder(dividingBy: 86_400) * 0.2
        assert(MemoryLayout<SolarUniforms>.stride == 37 * 16)
    }

    // MARK: - Frame state

    /// Works out the scene for this moment. `width` and `height` are the
    /// drawable's, `visible` the share of the height above the keyboard.
    func advance(_ input: SolarSceneInput, now: Double, wall: Date, width: Int, height: Int, pointScale: Double, visible: Double) {
        let delta = lastNow.map { min(max(now - $0, 0), 0.25) } ?? 0
        lastNow = now
        self.input = input
        let moving = !input.reduceMotion
        if moving {
            skyTime += delta
            waterStep = delta * input.waveSpeed
            waterTime += waterStep
            // Demo days run time-lapse clouds, but far slower than the sun.
            cloudTime += delta * (input.isDemo ? 2 + log2(input.speed) * 1.6 : 0.6 + 0.4 * (mood?.wind ?? 1))
        }
        frame += 1

        let next = SolarStage(width: Double(width), height: Double(height) * visible, fullHeight: Double(height), pointScale: pointScale)
        if next.whole != stage.whole { stageSettledAt = now }
        stage = next

        let date = input.date(at: wall)
        // After hours in the background, or a new place, yesterday's clouds are wrong.
        let place = SIMD2(input.latitude, input.longitude)
        let moved = lastPlace.map { max(abs($0.x - place.x), abs(remainder($0.y - place.y, 360))) > 2 } ?? false
        if let lastDate, moved || (!input.isDemo && abs(date.timeIntervalSince(lastDate)) > 900) { dropClouds(); mood = nil }
        lastDate = date
        lastPlace = place
        let sun = SolarCalculator.calculatePosition(date: date, latitude: input.latitude, longitude: input.longitude)
        let sunAltitude = sun.altitude.isFinite ? sun.altitude : 0
        let sunDial = SolarDial(altitude: sunAltitude, azimuth: sun.azimuth.isFinite ? sun.azimuth : 180, latitude: input.latitude)
        let sunAt = stage.position(on: sunDial, altitude: sunAltitude)
        let moon = MoonCalculator.calculateMoonData(date: date, latitude: input.latitude, longitude: input.longitude)
        let moonDial = SolarDial(altitude: moon.position.altitude, azimuth: moon.position.azimuth, latitude: input.latitude)
        let moonAt = stage.position(on: moonDial, altitude: moon.position.altitude)

        let night = SolarMath.smoothstep(-3, -13, sunAltitude)
        let mood = currentMood(date: date, night: night, delta: moving ? delta : .infinity)
        // A deck of cloud or fog keeps most of the light to itself.
        let shade = Float((1 - 0.94 * mood.overcast) * (1 - 0.85 * mood.fog))
        // What is left of a disc and its glitter seen through all that.
        let beam = (1 - SolarMath.smoothstep(0.15, 0.75, mood.overcast)) * pow(1 - mood.fog, 2)
        let seaLevel = SolarAir.transmittance(altitude: sunAltitude, height: 0.02, aerosol: mood.aerosol)
        let atCumulus = SolarAir.transmittance(altitude: sunAltitude, height: 1.7, aerosol: mood.aerosol)
        let atCirrus = SolarAir.transmittance(altitude: sunAltitude, height: 9, aerosol: mood.aerosol)
        let lit = moon.phaseInfo.illumination
        let moonUp = input.showMoon ? SolarMath.smoothstep(-1.5, 1.5, moon.position.altitude) : 0
        let moonStrength = pow(lit, 1.4) * moonUp * SolarMath.smoothstep(-4, -10, sunAltitude)
        let moonAir = SolarAir.transmittance(altitude: max(moon.position.altitude, 0.4), height: 0.02, aerosol: mood.aerosol)
        let moonAloft = moonAir * SIMD3(0.80, 0.90, 1.0) * Float(20 * 0.0011 * moonStrength)
        let moonLight = moonAloft * shade
        let useMoon = sunAltitude < -5
        let clearSky = SolarAmbient.radiance(sunAltitude: sunAltitude)
        // The harder it rains, the deeper the cloud it falls from.
        let grey = SIMD3<Float>(repeating: (clearSky * SIMD3(0.2126, 0.7152, 0.0722)).sum() * Float(0.8 - 0.35 * mood.rain))
        let gloom = Float(max(mood.overcast, mood.fog))
        let ambient = clearSky + (grey - clearSky) * (gloom * 0.85) + SIMD3(0.00030, 0.00042, 0.00085) * Float(night)
            + moonLight * 0.035
        let stars = input.showStars && !input.isLight
            ? (1 - SolarMath.smoothstep(-11, -3.5, sunAltitude)) * (1 - mood.fog) * (1 - SolarMath.smoothstep(0.6, 0.95, mood.overcast)) : 0

        var u = SolarUniforms()
        u.stage = SIMD4(Float(stage.width), Float(stage.height), Float(stage.horizon), Float(stage.focal))
        u.view = SIMD4(Float(width), Float(height), 0, Float(pointScale))
        u.clock = SIMD4(Float(waterTime.truncatingRemainder(dividingBy: 8_192)), Float(skyTime.truncatingRemainder(dividingBy: 4_096)), frame, Float(beam))
        u.sun = solarV4(stage.direction(sunAt), Float(sunAltitude * .pi / 180))
        u.moon = solarV4(stage.direction(moonAt), Float(moonStrength))
        let points = min(stage.width, stage.height) / pointScale
        let discScale = min(max((points / 620).squareRoot(), 0.8), 1.4) * pointScale
        let sunRadius = 19 * discScale
        let sinking = SolarMath.smoothstep(stage.horizon + sunRadius * 1.6, stage.horizon + sunRadius * 0.9, sunAt.y)
        u.sunDisc = SIMD4(Float(sunAt.x), Float(sunAt.y), Float(sunRadius), Float(sinking * beam))
        moonShown = input.showMoon && moon.position.altitude > -2 && moonAt.y < stage.horizon + 40 * pointScale
        let daylightMoon = SolarMath.mix(1, 0.75, SolarMath.smoothstep(-6, 4, sunAltitude))
        u.moonDisc = SIMD4(Float(moonAt.x), Float(moonAt.y), Float(18 * discScale), moonShown ? Float(daylightMoon * beam) : 0)
        let adapted = SolarAir.exposure(sunAltitude: sunAltitude, moonlight: moonStrength) * exp2(0.55 * mood.overcast + mood.pallor * (1 - night)
            + 1.7 * night * Double(gloom))
        u.sunLight = solarV4(seaLevel * 20 * shade, Float(adapted))
        // A closed deck passes on the light but not the sun's colour.
        let key = useMoon ? moonAloft * 1.3 : atCumulus * 20
        let keyGrey = SIMD3<Float>(repeating: (key * SIMD3(0.2126, 0.7152, 0.0722)).sum())
        u.cloudLight = solarV4(key + (keyGrey * 0.7 - key) * Float(mood.overcast * 0.9), useMoon ? 1 : 0)
        cloudy = mood.cumulus > 0.02 || mood.altocumulus > 0.02 || mood.cirrus > 0.02
        u.cirrusLight = solarV4(useMoon ? moonAloft * 1.5 : atCirrus * 20)
        u.skyLight = solarV4(ambient, Float(night))
        u.moonLight = solarV4(moonLight, Float(stars))
        u.composition = SIMD4(Float(min(input.intensity * 0.86, 1)), Float(min(input.intensity * (input.textOverWater ? 1.1 : 1.7), 1)), input.isLight ? 1 : 0, input.showGlare ? 1 : 0)
        u.weather = SIMD4(Float(mood.overcast), Float(mood.fog), Float(mood.rain), Float(mood.snow))
        fall = Precipitation.batches(rain: mood.rain, snow: mood.snow, sleetMix: mood.sleet,
                                     maxDrops: Int(1_500 / max(input.powerScale, 1)), maxFlakes: Int(800 / max(input.powerScale, 1)))
        strike(&u, storm: moving ? mood.lightning : 0, wall: wall)
        u.hazeTint = SIMD4(Float(mood.hazeTint.x), Float(mood.hazeTint.y), Float(mood.hazeTint.z), Float(mood.stratus))
        u.cloudShape = SIMD4(Float(mood.cumulus), Float(mood.cumulusHeight), Float(mood.altocumulus), Float(mood.cirrus))
        // Coarse steps here too: a new base height is a new pattern of clouds.
        u.cloudForm = SIMD4(Float((mood.cumulusBase * 4).rounded() / 4), mood.isReal ? 1 : 0, Float(mood.density), Float(mood.midSheet))
        // Coarse steps, since each one rebuilds the wave spectrum.
        let wind = ((2.6 + 9.5 * input.waveAmplitude) * mood.wind * 8).rounded() / 8
        u.water = SIMD4(Float(SolarStage.eyeHeight), Float(input.waveAmplitude), Float(input.reflectionStrength),
                        Float(SolarMath.smoothstep(4.5, 9, wind)))
        u.cascades = Self.patches
        // Seas run toward the viewer, a little across.
        let heading = SIMD2<Float>(0.50, -0.866)
        u.wind = SIMD4(heading.x, heading.y, Float(wind), Float(0.32 + 0.55 * input.waveAmplitude))
        setSky(&u, date: date)
        setMoon(&u, moon: moon, sunAt: sunAt, moonAt: moonAt, input: input)
        u.air = SIMD4(Float(mood.aerosol), input.showOcean ? 1 : 0, Float(1 + sunDial.progress), input.twinkle && moving ? 1 : 0)
        let lift = SolarMath.mix(0.58, 1, SolarMath.smoothstep(8, 68, sunDial.culmination))
        u.arc = SIMD4(Float(stage.width / 2), Float(stage.horizon), Float(stage.arcRadius.x), Float(stage.arcRadius.y * lift))
        starsShown = stars > 0.01

        meteors.advance(now: skyTime, dark: starsShown && moving ? stars : 0, stage: stage)
        if let m = meteors.current {
            u.meteor = SIMD4(Float(m.head.x), Float(m.head.y), Float(m.direction.x), Float(m.direction.y))
            u.meteorTail = SIMD4(Float(m.length), Float(m.brightness), 0, 0)
        }
        cloudInterval = input.isDemo ? min(20, max(0.7, 480 / input.speed)) : 20
        // Seabirds sit out fog and hard rain.
        let flyable = mood.fog < 0.55 && mood.rain + mood.snow < 0.6
        life.advance(input: input, now: skyTime, sunAltitude: sunAltitude, flyable: flyable, stage: stage)
        flyBirds()
        life.apply(to: &u)
        setClouds(&u)
        uniforms = u
        demand = currentDemand()
    }

    /// Weather, or a sky of its own, eased so that nothing outside changes in a blink.
    private func currentMood(date: Date, night: Double, delta: Double) -> SolarMood {
        let target: SolarMood
        if let source = input.weather, !input.isDemo {
            if weatherSource == nil, mood != nil, let lastNow {
                outdated = true
                settledAt = lastNow + 2.5
            }
            if source != weatherSource || abs(date.timeIntervalSince(weatherRead)) > 10 {
                weatherSource = source
                weatherRead = date
                conditions = source.conditions(date)
            }
            target = conditions.map { SolarMood(weather: $0, date: date, longitude: input.longitude) }
                ?? SolarMood(date: date, longitude: input.longitude, night: night)
        } else {
            weatherSource = nil
            target = SolarMood(date: date, longitude: input.longitude, night: night)
        }
        if var eased = mood, !input.isDemo {
            eased.ease(toward: target, by: 1 - exp(-delta / ((lastNow ?? 0) < settledAt + 2 ? 0.8 : 12)))
            mood = eased
        } else {
            mood = target
        }
        return mood ?? target
    }

    /// Lights the cloud, and now and then a channel down to the sea.
    private func strike(_ u: inout SolarUniforms, storm: Double, wall: Date) {
        flash = storm > 0.01 && input.showLightning && !input.isDemo ? input.weather?.lightning(wall, storm) : nil
        guard let flash, let weather = input.weather else { return }
        u.flash = SIMD4(flash.origin.x * Float(stage.width), flash.origin.y * Float(stage.height),
                        Float(flash.brightness) * 0.55 / u.sunLight.w, Float(flash.brightness))
        if flash.showsBolt, boltSeed != flash.seed {
            boltSeed = flash.seed
            // Metal takes this many segments inline.
            bolt = Array(weather.bolt(flash, Float(stage.horizon / stage.height) + 0.01).prefix(128))
        }
    }

    private func currentDemand() -> SolarDemand {
        guard !input.reduceMotion else {
            // Still pictures, once everything in them is painted.
            return SolarDemand(sky: cloudy && cloudA == nil ? 30 : 0.2, sea: 0)
        }
        let power = max(input.powerScale, 1)
        var sky = cloudy ? 8.0 : 2.0
        if starsShown && input.twinkle { sky = 12 }
        // The first clouds are painted a slice a frame, then fade in.
        if input.isDemo || (cloudy && cloudsSince.map { (lastNow ?? 0) - $0 < Self.cloudFade } ?? true) { sky = 30 }
        if life.isActive || meteors.current != nil || flash != nil || replacing || (lastNow ?? 0) < settledAt + 6 { sky = 30 }
        // Everything has to keep up with the keyboard.
        if isReframing { sky = 60 }
        return SolarDemand(sky: sky / power, sea: input.showOcean ? 30 / power : 0, fall: isFalling ? 30 / power : 0)
    }

    private func setSky(_ u: inout SolarUniforms, date: Date) {
        let d = date.timeIntervalSince1970 / 86_400 + 2_440_587.5 - 2_451_545.0
        let sidereal = (280.46061837 + 360.98564736629 * d + input.longitude) * .pi / 180
        let phi = input.latitude * .pi / 180
        let sl = Float(sin(sidereal)), cl = Float(cos(sidereal)), sp = Float(sin(phi)), cp = Float(cos(phi))
        let east = SIMD3<Float>(-sl, cl, 0), up = SIMD3<Float>(cp * cl, cp * sl, sp), south = SIMD3<Float>(sp * cl, sp * sl, -cp)
        // The view faces the equator, where the sun and moon cross.
        let facing: Float = input.latitude >= 0 ? 1 : -1
        u.equatorialX = solarV4(east * -facing)
        u.equatorialY = solarV4(up)
        u.equatorialZ = solarV4(south * facing)
    }

    private func setMoon(_ u: inout SolarUniforms, moon: MoonData, sunAt: SIMD2<Double>, moonAt: SIMD2<Double>, input: SolarSceneInput) {
        // The bright limb faces the sun as drawn.
        let to = SIMD2(sunAt.x - moonAt.x, moonAt.y - sunAt.y)
        let length = max((to * to).sum().squareRoot(), 1e-6)
        let tilt = -moon.position.parallacticAngle * .pi / 180
        u.moonAxes = SIMD4(Float(cos(tilt)), Float(sin(tilt)), Float(to.x / length), Float(to.y / length))
        let c = min(max(2 * moon.phaseInfo.illumination - 1, -1), 1)
        u.moonPhase = SIMD4(Float(c), Float((1 - c * c).squareRoot()), input.showEarthshine ? 1 : 0, input.showMaria ? 1 : 0)
        u.moonDisc.w *= Float(min(max(input.moonGlow, 0), 2))
    }

    private func setClouds(_ u: inout SolarUniforms) {
        guard cloudy, let a = cloudA else { u.cirrusLight.w = 0; return }
        u.cirrusLight.w = 1
        if !input.reduceMotion, let cloudsSince, let lastNow {
            u.cirrusLight.w = Float(SolarMath.smoothstep(0, Self.cloudFade, lastNow - cloudsSince))
        }
        let wind = Self.cloudWind / Self.cloudBase
        let sinceA = wind * (cloudTime - a.time)
        var shown = 0.0, sinceB = SIMD2<Double>.zero
        if let b = cloudB {
            sinceB = wind * (cloudTime - b.time)
            shown = blendNow
        }
        u.cloudCamera = SIMD4(Float(a.stage.width), Float(a.stage.horizon), Float(a.stage.focal), Float(shown))
        u.cloudShift = SIMD4(Float(sinceA.x), Float(sinceA.y), Float(sinceB.x), Float(sinceB.y))
    }

    private var blendNow: Double {
        SolarMath.mix(blend.from, 1, SolarMath.smoothstep(blend.start, blend.end, cloudTime))
    }

    // MARK: - Shared work

    /// Paints whatever has gone stale. `sky` is false on frames that only draw water.
    func encodeShared(_ command: MTLCommandBuffer, now: Double, sky: Bool) throws {
        try ensureTextures()
        if sky {
            encodeAir(command)
            encodeBackdrop(command, now: now)
            try encodeClouds(command, now: now)
            // Keyframes may have changed hands; this frame has to match them.
            setClouds(&uniforms)
            encodeMirror(command)
        }
        if input.showOcean { encodeWaves(command) }
    }

    private func encodeAir(_ command: MTLCommandBuffer) {
        let aerosol = Double(uniforms.air.x), sun = Double(uniforms.sun.w)
        let moon = Double(asin(min(max(uniforms.moon.y, -1), 1)))
        let newAir = abs(aerosol - tabulatedAerosol) > 0.02
        // Finer steps while the light is changing fastest.
        let grain = abs(sun) < 0.14 ? 0.00012 : 0.0012
        let newSun = newAir || !(abs(sun - tabulatedSun) < grain)
        let newMoon = uniforms.moon.w > 0 && (newAir || !(abs(moon - tabulatedMoon) < 0.008))
        guard newSun || newMoon, let encoder = command.makeComputeCommandEncoder() else { return }
        encoder.label = "Solar air"
        var haze = Float(aerosol)
        func run(_ state: MTLComputePipelineState, _ target: MTLTexture) {
            encoder.setComputePipelineState(state)
            encoder.dispatchThreadgroups(MTLSize(width: (target.width + 7) / 8, height: (target.height + 7) / 8, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        if newAir {
            encoder.setBytes(&haze, length: 4, index: 0)
            encoder.setTexture(transmittance, index: 0)
            run(context.transmittance, transmittance)
            encoder.setTexture(multiple, index: 0)
            encoder.setTexture(transmittance, index: 1)
            run(context.multiScatter, multiple)
            tabulatedAerosol = aerosol
        }
        func view(_ gas: MTLTexture, _ mist: MTLTexture, altitude: Double) {
            var params = SIMD4<Float>(haze, Float(altitude), 0, 0)
            encoder.setBytes(&params, length: 16, index: 0)
            encoder.setTexture(gas, index: 0)
            encoder.setTexture(mist, index: 1)
            encoder.setTexture(transmittance, index: 2)
            encoder.setTexture(multiple, index: 3)
            run(context.skyView, gas)
        }
        if newSun { view(sunGas, sunHaze, altitude: sun); tabulatedSun = sun }
        if newMoon { view(moonGas, moonHaze, altitude: moon); tabulatedMoon = moon }
        encoder.endEncoding()
        lastBackdrop = -.infinity
    }

    private func encodeBackdrop(_ command: MTLCommandBuffer, now: Double) {
        guard let backdropSky, let backdropHaze else { return }
        // The Milky Way wheels about a quarter pixel a second.
        guard backdropStage != stage || now - lastBackdrop > (starsShown ? 2 : 15) else { return }
        let galaxy = context.galaxy(starsShown, command: command)
        let pass = MTLRenderPassDescriptor()
        for (i, texture) in [backdropSky, backdropHaze].enumerated() {
            pass.colorAttachments[i].texture = texture
            pass.colorAttachments[i].loadAction = .dontCare
            pass.colorAttachments[i].storeAction = .store
        }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Solar backdrop"
        encoder.setRenderPipelineState(context.backdrop)
        bind(encoder)
        encoder.setFragmentTexture(sunGas, index: 0)
        encoder.setFragmentTexture(sunHaze, index: 1)
        encoder.setFragmentTexture(moonGas, index: 2)
        encoder.setFragmentTexture(moonHaze, index: 3)
        encoder.setFragmentTexture(galaxy, index: 4)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        backdropStage = stage
        lastBackdrop = now
    }

    private func encodeMirror(_ command: MTLCommandBuffer) {
        guard let mirror else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = mirror
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Solar mirror"
        encoder.setRenderPipelineState(context.mirror)
        bind(encoder)
        bindSky(encoder)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: mirror)
        blit.endEncoding()
    }

    // MARK: Clouds

    private func encodeClouds(_ command: MTLCommandBuffer, now: Double) throws {
        guard cloudy else { return }
        let view = stage.whole
        if cloudA?.stage != view {
            // Nothing fits this view yet. Older clouds stay up, reprojected, until
            // the size holds still and new ones are painted a slice at a time.
            guard cloudA == nil || now - stageSettledAt > 0.35 else { return }
            if painting?.key.stage != view {
                if let painting { spareClouds.append(painting.key.texture) }
                painting = try beginKeyframe(at: cloudTime + 0.4)
            }
            guard var current = painting else { return }
            paint(&current, tiles: input.reduceMotion ? 6 : 2, command)
            guard current.tile >= Self.cloudTiles else { painting = current; return }
            recycle(cloudA); recycle(cloudB)
            if cloudA == nil { cloudsSince = now }
            cloudA = current.key
            cloudB = nil
            painting = nil
        }
        if let b = cloudB, cloudTime >= blend.end {
            recycle(cloudA)
            cloudA = b
            cloudB = nil
        }
        if outdated {
            // Clouds on their way in arrive at once, then the right ones replace them.
            outdated = false
            replacing = true
            if cloudB != nil { blend = (blendNow, cloudTime, cloudTime + 1.5) }
            if let painting { spareClouds.append(painting.key.texture) }
            painting = nil
        }
        if replacing {
            // The mood needs a moment to settle first.
            guard cloudB == nil, now > settledAt else { return }
            var current = try painting ?? beginKeyframe(at: cloudTime + 3)
            paint(&current, tiles: 4, command)
            painting = current
            guard current.tile >= Self.cloudTiles else { return }
            cloudB = current.key
            blend = (0, cloudTime, cloudTime + 3)
            painting = nil
            replacing = false
        }
        if painting == nil {
            let after = cloudB?.time ?? cloudA!.time
            // Fallen behind (a pause, a faster demo): pick up from here.
            let start = max(after, cloudTime - cloudInterval * 0.5)
            painting = try beginKeyframe(at: start + cloudInterval)
        }
        if var current = painting {
            let began = current.key.time - cloudInterval * (cloudB == nil ? 1 : 2)
            // The second keyframe arrives quickly so the first is never stretched far.
            let span = cloudInterval * (cloudB == nil ? 0.12 : 0.85)
            let due = Int(((cloudTime - began) / span * Double(Self.cloudTiles)).rounded(.up))
            let tiles = min(max(due - current.tile, 0), Self.cloudTiles - current.tile)
            if tiles > 0 { paint(&current, tiles: tiles, command) }
            if current.tile >= Self.cloudTiles, cloudB == nil {
                cloudB = current.key
                blend = (0, max(cloudA!.time, cloudTime), current.key.time)
                painting = nil
            } else {
                painting = current
            }
        }
    }

    private func dropClouds() {
        recycle(cloudA); recycle(cloudB)
        if let painting { spareClouds.append(painting.key.texture) }
        cloudA = nil
        cloudB = nil
        painting = nil
        cloudsSince = nil
        outdated = false
        replacing = false
    }

    private func recycle(_ key: Keyframe?) { if let key { spareClouds.append(key.texture) } }

    private func beginKeyframe(at time: Double) throws -> Painting {
        let scale = 0.5
        let view = stage.whole
        let width = max(16, Int(view.width * scale * 1.24)), height = max(16, Int(view.horizon * scale * 1.12))
        spareClouds.removeAll { $0.width != width || $0.height != height }
        let texture = try spareClouds.popLast() ?? makeTexture(width: width, height: height, usage: [.shaderRead, .shaderWrite], label: "Solar clouds")
        var u = uniforms
        u.cloudCamera = SIMD4(Float(view.width), Float(view.horizon), Float(view.focal), 0)
        // Every layer crosses the view at the same rate, so a higher one drifts faster.
        let drift = Self.cloudWind * time * Double(u.cloudForm.x) / Self.cloudBase
        let evolve = (time * 0.00045).truncatingRemainder(dividingBy: 64)
        u.cloudField = SIMD4(Float(drift.x), Float(drift.y), Float(evolve), 0.37)
        return Painting(key: Keyframe(texture: texture, time: time, stage: view), uniforms: u)
    }

    private func paint(_ painting: inout Painting, tiles: Int, _ command: MTLCommandBuffer) {
        guard let encoder = command.makeComputeCommandEncoder() else { return }
        encoder.label = "Solar clouds"
        encoder.setComputePipelineState(context.cloudTile)
        encoder.setBytes(&painting.uniforms, length: MemoryLayout<SolarUniforms>.stride, index: 0)
        let texture = painting.key.texture
        encoder.setTexture(texture, index: 0)
        encoder.setTexture(context.shapeNoise, index: 1)
        encoder.setTexture(context.detailNoise, index: 2)
        let columns = 6, rows = Self.cloudTiles / columns
        let w = (texture.width + columns - 1) / columns, h = (texture.height + rows - 1) / rows
        for _ in 0..<tiles where painting.tile < Self.cloudTiles {
            let column = painting.tile % columns, row = painting.tile / columns
            var origin = SIMD4<UInt32>(UInt32(column * w), UInt32(row * h), 0, 0)
            encoder.setBytes(&origin, length: 16, index: 1)
            // Whole groups may spill into the next tile, which repaints the same texels.
            encoder.dispatchThreadgroups(MTLSize(width: (w + 7) / 8, height: (h + 7) / 8, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            painting.tile += 1
        }
        encoder.endEncoding()
    }

    // MARK: Water

    private func encodeWaves(_ command: MTLCommandBuffer) {
        guard let encoder = command.makeComputeCommandEncoder() else { return }
        encoder.label = "Solar waves"
        waveParams.cascades = Self.patches
        waveParams.wind = uniforms.wind
        waveParams.step = SIMD4(Float(waterTime.truncatingRemainder(dividingBy: 8_192)), Float(waterStep), Float(exp(-waterStep / 2.6)), 17)
        encoder.setBytes(&waveParams, length: MemoryLayout<SolarWaveParams>.stride, index: 1)
        if spectrumWind != uniforms.wind {
            spectrumWind = uniforms.wind
            encoder.setComputePipelineState(context.waveSpectrum)
            encoder.setBuffer(spectrum, offset: 0, index: 0)
            encoder.dispatchThreadgroups(MTLSize(width: 16, height: 16, depth: 4), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        let groups = MTLSize(width: 128, height: 4, depth: 1), line = MTLSize(width: 64, height: 1, depth: 1)
        encoder.setBuffer(spectrum, offset: 0, index: 0)
        encoder.setBuffer(waveWork, offset: 0, index: 2)
        encoder.setBuffer(foam, offset: 0, index: 3)
        encoder.setTexture(displacement, index: 0)
        encoder.setTexture(slope, index: 1)
        for state in [context.waveRows, context.waveColumns] {
            encoder.setComputePipelineState(state)
            encoder.setThreadgroupMemoryLength(2 * 128 * 16, index: 0)
            encoder.setThreadgroupMemoryLength(2 * 128 * 16, index: 1)
            encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: line)
        }
        // Levels 1 to 4 from the full size, then 5 to 7 from level 4.
        encoder.setComputePipelineState(context.waveMips)
        for (from, count, groups) in [(0, 4, 8), (4, 3, 1)] {
            var levels = UInt32(count)
            encoder.setBytes(&levels, length: 4, index: 0)
            for i in 0...4 {
                let level = min(from + i, 7)
                encoder.setTexture(displacementLevels[level], index: i * 2)
                encoder.setTexture(slopeLevels[level], index: i * 2 + 1)
            }
            encoder.setThreadgroupMemoryLength(64 * 16, index: 0)
            encoder.setThreadgroupMemoryLength(64 * 16, index: 1)
            encoder.dispatchThreadgroups(MTLSize(width: groups, height: groups, depth: 4), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        encoder.endEncoding()
    }

    // MARK: - Display

    /// Which of two overlapping layers is being drawn, and how many rows they share.
    enum Layer { case whole, upper(overlap: Int), lower(overlap: Int) }

    /// Scene px from which the water's own layer can start: over the highest
    /// far crest, and clear of a low sun or moon, whose brightness no
    /// cross-fade could hide.
    func jointTop(overlap: Double) -> Double {
        let scale = stage.pointScale
        var top = stage.horizon - 7 * scale - overlap
        for _ in 0..<2 {
            for disc in [uniforms.sunDisc, uniforms.moonDisc] where disc.w > 0 {
                let y = Double(disc.y), margin = Double(disc.z) * 3
                if y + margin > top, y - margin < top + overlap { top = y - margin - overlap }
            }
        }
        return top
    }

    /// Draws the part of the scene from `top` px down into the pass's target.
    func encode(_ command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, width: Int, height: Int, top: Int, layer: Layer = .whole) {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = top == 0 ? "Solar sky" : "Solar sea"
        var u = uniforms
        u.view = SIMD4(Float(width), Float(height), Float(top), uniforms.view.w)
        var shared = 0, sharedRow = 0
        switch layer {
        case .whole: break
        case .upper(let overlap):
            (shared, sharedRow) = (overlap, height - overlap)
            u.joint = SIMD4(Float(top + sharedRow), Float(overlap), 1, 0)
        case .lower(let overlap):
            shared = overlap
            u.joint = SIMD4(Float(top), Float(overlap), 2, 0)
        }
        encoder.setVertexBytes(&u, length: MemoryLayout<SolarUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&u, length: MemoryLayout<SolarUniforms>.stride, index: 0)
        encoder.setDepthStencilState(context.depthIgnored)
        let horizon = Int(stage.horizon) - top
        let sky = min(horizon + Int(6 * uniforms.view.w), height)
        if sky > 0 {
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: sky))
            encoder.setRenderPipelineState(context.sky)
            bindSky(encoder)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.setVertexTexture(cloudA?.texture ?? mirror, index: 2)
            encoder.setVertexTexture(cloudB?.texture ?? cloudA?.texture ?? mirror, index: 3)
            if starsShown {
                encoder.setRenderPipelineState(context.star)
                encoder.setVertexBuffer(context.stars, offset: 0, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: context.starCount)
            }
            if meteors.current != nil {
                encoder.setRenderPipelineState(context.meteor)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            if moonShown, !input.isLight {
                encoder.setRenderPipelineState(context.moon)
                encoder.setFragmentTexture(moonTexture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            if input.showArcTrack {
                encoder.setRenderPipelineState(context.arc)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 322)
            }
            if let flash, flash.showsBolt, !input.isLight, !bolt.isEmpty {
                encoder.setRenderPipelineState(context.bolt)
                bolt.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { encoder.setVertexBytes(base, length: raw.count, index: 1) }
                }
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: bolt.count)
            }
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: height))
        }
        if horizon < height {
            encoder.setFragmentTexture(mirror, index: 2)
            // A keyboard hides the water below the scene; keep only its colour there.
            let shown = isReframing ? height : min(Int(stage.height + 48 * stage.pointScale) - top, height)
            if input.showOcean, shown < height {
                encoder.setScissorRect(MTLScissorRect(x: 0, y: max(shown, 0), width: width, height: height - max(shown, 0)))
                encoder.setRenderPipelineState(context.stillWater)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: max(shown, 1)))
            }
            if input.showOcean, shown > 0 {
                encoder.setDepthStencilState(context.depthNearest)
                encoder.setRenderPipelineState(context.sea)
                let rows = 136, span = max(stage.height - stage.horizon, 1)
                // Rows run well past the bottom, since crests lift, and more so in a gale.
                let beyond = 2.5 + 3 * SolarMath.smoothstep(6, 14, Double(uniforms.wind.z))
                var mesh = SIMD2<Float>(Float(rows), Float(max(beyond, (Double(shown + top) - stage.horizon) / span * 1.4)))
                encoder.setVertexBytes(&mesh, length: 8, index: 1)
                encoder.setVertexTexture(displacement, index: 0)
                encoder.setVertexTexture(cloudA?.texture ?? mirror, index: 2)
                encoder.setVertexTexture(cloudB?.texture ?? cloudA?.texture ?? mirror, index: 3)
                encoder.setFragmentTexture(displacement, index: 0)
                encoder.setFragmentTexture(slope, index: 1)
                encoder.setFragmentTexture(context.shapeNoise, index: 3)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (256 + 1), instanceCount: rows)
                encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: height))
            } else if !input.showOcean {
                encoder.setRenderPipelineState(context.stillWater)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            drawBirds(encoder, reflected: true)
        }
        drawWhale(encoder)
        drawBirds(encoder, reflected: false)
        drawSpray(encoder)
        if shared > 0 {
            encoder.setDepthStencilState(context.depthIgnored)
            encoder.setRenderPipelineState(context.joint)
            encoder.setScissorRect(MTLScissorRect(x: 0, y: sharedRow, width: width, height: shared))
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
    }

    var isFalling: Bool { !fall.isEmpty }

    /// Draws rain, snow, and sleet over the whole view. They have a layer to
    /// themselves, so the sky behind them can go on resting between frames.
    func encodeFall(_ command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, width: Int, height: Int) {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Solar rain and snow"
        var u = uniforms
        u.view = SIMD4(Float(width), Float(height), 0, uniforms.view.w)
        encoder.setVertexBytes(&u, length: MemoryLayout<SolarUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&u, length: MemoryLayout<SolarUniforms>.stride, index: 0)
        encoder.setRenderPipelineState(context.fall)
        let breeze = Float(mood?.breeze ?? 0)
        for batch in fall {
            let color = Precipitation.color(snow: batch.isSnow, isLight: input.isLight, daylight: 1 - u.skyLight.w, flash: u.flash.w)
            var record = SolarFall(batch: SIMD4(batch.kind, batch.count, breeze * 0.8, breeze), color: solarV4(color, 0.2 + 0.5 * breeze))
            encoder.setVertexBytes(&record, length: MemoryLayout<SolarFall>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.instances)
        }
        encoder.endEncoding()
    }

    private var moonTexture: MTLTexture?

    /// The moon's map has to be painted outside a render pass.
    func prepareMaps(_ command: MTLCommandBuffer) {
        if moonShown, moonTexture == nil { moonTexture = context.moonSurface(command: command) }
    }

    // MARK: Wildlife

    /// Poses every bird into this frame's buffer; frames in flight keep theirs.
    private func flyBirds() {
        birdDraws = []
        birdBuffer = nil
        let groups = life.birds()
        guard !groups.isEmpty else { return }
        let stride = MemoryLayout<SolarBirdInstance>.stride
        if birdBuffers.isEmpty {
            birdBuffers = (0..<4).compactMap { _ in context.device.makeBuffer(length: Self.birdCapacity * stride, options: .storageModeShared) }
        }
        guard birdBuffers.count == 4 else { return }
        let buffer = birdBuffers[Int(frame) % 4]
        var first = 0
        for group in groups {
            let count = min(group.instances.count, Self.birdCapacity - first)
            guard count > 0 else { break }
            group.instances.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                (buffer.contents() + first * stride).copyMemory(from: base, byteCount: count * stride)
            }
            birdDraws.append((group.species, first, count, group.instances.prefix(count).contains { $0.origin.w < 5 }))
            first += count
        }
        birdBuffer = buffer
    }

    private func drawBirds(_ encoder: MTLRenderCommandEncoder, reflected: Bool) {
        guard let birdBuffer else { return }
        encoder.setRenderPipelineState(reflected ? context.birdReflection : context.bird)
        encoder.setDepthStencilState(reflected ? context.depthIgnored : context.depthNearest)
        encoder.setVertexBuffer(context.birdVertices, offset: 0, index: 1)
        encoder.setFragmentTexture(mirror, index: 2)
        for draw in birdDraws where !reflected || draw.low {
            let range = context.birdRanges[draw.species.rawValue]
            encoder.setVertexBuffer(birdBuffer, offset: draw.first * MemoryLayout<SolarBirdInstance>.stride, index: 2)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: range.indexCount, indexType: .uint16, indexBuffer: context.birdIndices,
                                          indexBufferOffset: range.indexStart * 2, instanceCount: draw.count)
        }
    }

    private func drawWhale(_ encoder: MTLRenderCommandEncoder) {
        guard let whale = life.whale, life.now - whale.began < whale.duration else { return }
        encoder.setRenderPipelineState(context.whale)
        encoder.setDepthStencilState(context.depthNearest)
        encoder.setVertexBuffer(context.whaleVertices, offset: 0, index: 1)
        let pose = whale.pose(now: life.now)
        pose.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 2) }
        var origin = SIMD4<Float>(Float(whale.place.x), Float(whale.place.y), 0, 0)
        encoder.setVertexBytes(&origin, length: 16, index: 3)
        encoder.setFragmentTexture(mirror, index: 2)
        encoder.setFragmentTexture(context.shapeNoise, index: 3)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: context.whaleIndexCount, indexType: .uint16,
                                      indexBuffer: context.whaleIndices, indexBufferOffset: 0)
    }

    private func drawSpray(_ encoder: MTLRenderCommandEncoder) {
        guard let whale = life.whale else { return }
        for burst in whale.bursts {
            let age = life.now - burst.born
            guard age > 0, age < burst.life else { continue }
            var record = SolarSprayRecord(origin: solarV4(SIMD3<Float>(burst.origin), Float(burst.kind.rawValue)),
                                          direction: solarV4(SIMD3<Float>(burst.direction), Float(age)),
                                          style: SIMD4(Float(burst.strength), Float(burst.seed), Float(burst.life), Float(burst.count)))
            encoder.setRenderPipelineState(context.spray)
            encoder.setDepthStencilState(context.depthTested)
            encoder.setVertexBytes(&record, length: MemoryLayout<SolarSprayRecord>.stride, index: 1)
            encoder.setFragmentTexture(context.shapeNoise, index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: burst.count)
        }
    }

    private func bind(_ encoder: MTLRenderCommandEncoder) {
        var u = uniforms
        encoder.setVertexBytes(&u, length: MemoryLayout<SolarUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&u, length: MemoryLayout<SolarUniforms>.stride, index: 0)
    }
    private func bindSky(_ encoder: MTLRenderCommandEncoder) {
        encoder.setFragmentTexture(backdropSky, index: 0)
        encoder.setFragmentTexture(backdropHaze, index: 1)
        encoder.setFragmentTexture(cloudA?.texture ?? backdropSky, index: 2)
        encoder.setFragmentTexture(cloudB?.texture ?? cloudA?.texture ?? backdropSky, index: 3)
        encoder.setFragmentTexture(context.shapeNoise, index: 4)
    }

    // MARK: Textures

    private func makeTexture(width: Int, height: Int, usage: MTLTextureUsage = [.renderTarget, .shaderRead],
                             mipmapped: Bool = false, label: String) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: mipmapped)
        descriptor.usage = usage
        descriptor.storageMode = .private
        guard let texture = context.device.makeTexture(descriptor: descriptor) else { throw Failure.unavailable(label) }
        texture.label = label
        return texture
    }

    private func ensureTextures() throws {
        // Sized for the whole view, so a keyboard's slide reuses them.
        let width = max(8, Int(stage.width) / 2), height = max(8, Int(stage.whole.horizon) / 2)
        if backdropSky?.width != width || backdropSky?.height != height {
            let sky = try makeTexture(width: width, height: height, label: "Solar backdrop")
            let haze = try makeTexture(width: width, height: height, label: "Solar haze")
            backdropSky = sky
            backdropHaze = haze
            lastBackdrop = -.infinity
        }
        let shrink = min(1, 320 / Double(max(width, height)))
        let mirrorWidth = max(8, Int(Double(width) * shrink)), mirrorHeight = max(8, Int(Double(height) * shrink))
        if mirror?.width != mirrorWidth || mirror?.height != mirrorHeight {
            mirror = try makeTexture(width: mirrorWidth, height: mirrorHeight, mipmapped: true, label: "Solar mirror")
        }
    }

    /// Frees what depends on the size while nothing is showing.
    func releaseTextures() {
        backdropSky = nil
        backdropHaze = nil
        mirror = nil
        dropClouds()
        spareClouds = []
        backdropStage = nil
        tabulatedSun = .nan
    }
}

/// Irradiance over pi from the whole sky for a sun altitude, measured from the
/// tables in average air.
nonisolated enum SolarAmbient {
    private static let table: [(Double, SIMD3<Float>)] = [
        (-12, SIMD3(0.0000002, 0.0000002, 0.0000004)), (-10, SIMD3(0.000002, 0.000002, 0.000005)),
        (-8, SIMD3(0.000038, 0.000039, 0.000110)), (-6, SIMD3(0.000358, 0.000296, 0.000615)),
        (-4, SIMD3(0.003552, 0.003050, 0.006178)), (-2, SIMD3(0.017888, 0.014391, 0.022345)),
        (0, SIMD3(0.051130, 0.049851, 0.068313)), (2, SIMD3(0.079528, 0.097456, 0.131785)),
        (5, SIMD3(0.107375, 0.162242, 0.249846)), (12, SIMD3(0.139201, 0.248957, 0.458144)),
        (30, SIMD3(0.169556, 0.332170, 0.692117)), (75, SIMD3(0.195579, 0.397741, 0.873343)),
    ]

    static func radiance(sunAltitude: Double) -> SIMD3<Float> {
        guard let first = table.first, let last = table.last, sunAltitude > first.0 else { return .zero }
        for (a, b) in zip(table, table.dropFirst()) where sunAltitude < b.0 {
            // Twilight falls by the same factor each degree, so blend in logs.
            let t = Float((sunAltitude - a.0) / (b.0 - a.0))
            func blend(_ x: Float, _ y: Float) -> Float { exp(log(x) * (1 - t) + log(y) * t) }
            return SIMD3(blend(a.1.x, b.1.x), blend(a.1.y, b.1.y), blend(a.1.z, b.1.z))
        }
        return last.1
    }
}

/// A shooting star now and then on dark nights.
nonisolated struct SolarMeteors {
    struct Streak { var head: SIMD2<Double>, direction: SIMD2<Double>, length: Double, brightness: Double }
    private var nextAt = Double.nan
    private var began = -Double.infinity
    private var start = SIMD2<Double>.zero
    private var direction = SIMD2<Double>(1, 0)
    private var travel = 0.0
    private var duration = 0.8
    private(set) var current: Streak?

    mutating func advance(now: Double, dark: Double, stage: SolarStage) {
        guard dark > 0.6 else { current = nil; nextAt = .nan; return }
        if nextAt.isNaN { nextAt = now + .random(in: 25...140) }
        if now >= nextAt {
            began = now
            nextAt = now + .random(in: 45...260)
            let angle = Double.random(in: 0.18...0.85) * (Bool.random() ? 1 : -1)
            direction = SIMD2(cos(angle) * (Bool.random() ? 1 : -1), abs(sin(angle)))
            start = SIMD2(.random(in: 0.15...0.85) * stage.width, .random(in: 0.05...0.45) * stage.horizon)
            travel = .random(in: 0.16...0.38) * max(stage.width, stage.height) * 0.7
            duration = .random(in: 0.45...1.0)
        }
        let t = (now - began) / duration
        guard t >= 0, t < 1.25 else { current = nil; return }
        let run = min(t, 1)
        let glow = SolarMath.smoothstep(0, 0.25, t) * (1 - SolarMath.smoothstep(0.75, 1.25, t))
        current = Streak(head: start + direction * (travel * run), direction: direction,
                         length: travel * min(run * 1.3, 0.55) * (1 - max(t - 1, 0) * 2.5), brightness: glow * 1.3)
    }
}
