// SolarSceneInput.swift
// rootshell

import Foundation

/// Everything the SwiftUI layer hands the renderer; the rest is derived per frame.
nonisolated struct SolarSceneInput: Equatable, Sendable {
    var latitude = 37.77
    var longitude = -122.42
    var intensity = 0.35
    /// Above 1 the day runs this many times faster, from `demoStart`.
    var speed = 1.0
    var demoStart = Date.distantPast
    /// The weather outside; without it the sky makes up its own.
    var weather: SolarWeatherSource?
    /// Off for Reduce Motion and Dim Flashing Lights too.
    var showLightning = true
    var showOcean = true
    /// Text runs over the water, which then holds back like the sky.
    var textOverWater = true
    var waveAmplitude = 0.4
    var reflectionStrength = 0.6
    var waveSpeed = 1.0
    var showWhale = true
    var showBirds = true
    var showArcTrack = false
    var showGlare = true
    var showStars = true
    var twinkle = true
    var showMoon = true
    var moonGlow = 1.0
    var showMaria = true
    var showEarthshine = true
    var isLight = false
    var reduceMotion = false
    /// Stretches frame intervals to save power.
    var powerScale = 1.0
    /// Points the keyboard covers; the scene fits above them.
    var bottomInset: CGFloat = 0

    var isDemo: Bool { speed > 1 }

    /// The moment being shown.
    func date(at wall: Date) -> Date {
        isDemo ? demoStart.addingTimeInterval(wall.timeIntervalSince(demoStart) * speed) : wall
    }
}
